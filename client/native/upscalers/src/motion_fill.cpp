#include "motion_fill.h"

#include <godot_cpp/classes/rd_sampler_state.hpp>
#include <godot_cpp/classes/rd_shader_source.hpp>
#include <godot_cpp/classes/rd_shader_spirv.hpp>
#include <godot_cpp/classes/rd_texture_format.hpp>
#include <godot_cpp/classes/rd_texture_view.hpp>
#include <godot_cpp/classes/rd_uniform.hpp>
#include <godot_cpp/classes/rendering_device.hpp>
#include <godot_cpp/classes/rendering_server.hpp>
#include <godot_cpp/variant/callable_method_pointer.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/projection.hpp>
#include <godot_cpp/variant/typed_array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
#include <godot_cpp/variant/vector2i.hpp>

#include <cstring>

using namespace godot;

// Godot's own derivation (servers/rendering/renderer_rd/shaders/effects/motion_vector_inc.glsl, MIT) for the pixels
// its motion pass left at the (-1, -1) clear value, as FSR 2.2's LoadInputMotionVector does it
// (FFX_FSR2_OPTION_GODOT_DERIVE_INVALID_MOTION_VECTORS); the rest copied as they are. Units stay Godot's: previous
// minus current position in UV.
static const char *FILL_SHADER = R"(#version 450

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(set = 0, binding = 0) uniform sampler2D depth_buffer;
layout(set = 0, binding = 1) uniform sampler2D velocity_in;
layout(rg16f, set = 0, binding = 2) uniform restrict writeonly image2D velocity_out;
layout(set = 0, binding = 3) uniform sampler2D color_buffer;
layout(r8, set = 0, binding = 4) uniform restrict writeonly image2D reactive_out;
layout(r32f, set = 0, binding = 5) uniform restrict writeonly image2D depth_out;

layout(push_constant, std430) uniform Params {
	highp mat4 reprojection_matrix;
	vec2 resolution;
	vec2 pad; // x: the reactive mask's ceiling (0.9 as Godot's FSR 2.2), y: write_reactive (> 0.5)
	float z_near;
	float z_far;
	float remap_ortho_depth;
	float _pad2;
}
params;

vec2 derive_motion_vector(vec2 uv, float depth, mat4 reprojection_matrix) {
	vec4 previous_pos_ndc = reprojection_matrix * vec4(uv * 2.0f - 1.0f, depth * 2.0f - 1.0f, 1.0f);
	return 0.5f + (previous_pos_ndc.xy / previous_pos_ndc.w) * 0.5f - uv;
}

void main() {
	ivec2 pos = ivec2(gl_GlobalInvocationID.xy);
	if (any(greaterThanEqual(vec2(pos), params.resolution))) {
		return;
	}
	vec2 velocity = texelFetch(velocity_in, pos, 0).xy;
	bool need_mv = all(lessThanEqual(velocity, vec2(-1.0f, -1.0f)));
	bool do_remap = params.remap_ortho_depth > 0.5f;
	float depth = 0.0f;
	if (need_mv || do_remap) {
		depth = texelFetch(depth_buffer, pos, 0).x;
	}
	if (need_mv) {
		vec2 uv = (vec2(pos) + 0.5f) / params.resolution;
		velocity = derive_motion_vector(uv, depth, params.reprojection_matrix);
	}
	imageStore(velocity_out, pos, vec4(velocity, 0.0f, 0.0f));
	// Godot's FSR 2.2 reads its reactive mask from the colour buffer's alpha (get_internal_texture_reactive, clamped
	// to 0.9 by FFX_FSR2_OPTION_GODOT_REACTIVE_MASK_CLAMP); the looks and belt_reactive.gdshader write it there.
	if (params.pad.y > 0.5f) {
		imageStore(reactive_out, pos, vec4(min(texelFetch(color_buffer, pos, 0).a, params.pad.x), 0.0f, 0.0f, 0.0f));
	}
	if (do_remap) {
		float d_clamped = clamp(depth, 0.0f, 1.0f);
		float d_persp = 0.0f;
		if (d_clamped >= 1.0f) {
			d_persp = 1.0f;
		} else if (d_clamped > 0.0f) {
			float z_view = mix(params.z_far, params.z_near, d_clamped);
			float denom = z_view * max(params.z_far - params.z_near, 1e-5f);
			d_persp = clamp((params.z_near * (params.z_far - z_view)) / max(denom, 1e-5f), 0.0f, 1.0f);
		}
		imageStore(depth_out, pos, vec4(d_persp, 0.0f, 0.0f, 0.0f));
	}
}
)";

struct FillPush {
	float reprojection[16];
	float resolution[2];
	float pad[2];
	float z_near;
	float z_far;
	float remap_ortho_depth;
	float _pad2;
};
static_assert(sizeof(FillPush) == 96, "FillPush std430 size");

std::string MotionFill::problem() const {
	std::lock_guard<std::mutex> lock(text_lock);
	return problem_;
}

void MotionFill::set_problem(const std::string &p_why) {
	std::lock_guard<std::mutex> lock(text_lock);
	if (problem_ != p_why) {
		problem_ = p_why;
		UtilityFunctions::print(String("Upscaling: motion vectors: ") + String::utf8(p_why.c_str()));
	}
}

bool MotionFill::ensure_pipeline(RenderingDevice *p_rd) {
	// failed first: a pipeline made but no sampler (or a later texture or uniform set that couldn't be made) isn't
	// retried every frame with an engine error each time.
	if (failed) {
		return false;
	}
	if (pipeline.is_valid()) {
		return true;
	}
	failed = true;
	Ref<RDShaderSource> source;
	source.instantiate();
	source->set_stage_source(RenderingDevice::SHADER_STAGE_COMPUTE, FILL_SHADER);
	Ref<RDShaderSPIRV> spirv = p_rd->shader_compile_spirv_from_source(source);
	if (spirv.is_null()) {
		set_problem("the fill shader didn't compile (no SPIR-V): raw velocity handed over");
		return false;
	}
	String error = spirv->get_stage_compile_error(RenderingDevice::SHADER_STAGE_COMPUTE);
	if (!error.is_empty()) {
		set_problem(std::string("the fill shader didn't compile: ") + error.utf8().get_data());
		return false;
	}
	shader = p_rd->shader_create_from_spirv(spirv, "Zenith upscaler motion fill");
	if (!shader.is_valid()) {
		set_problem("the fill shader wasn't made: raw velocity handed over");
		return false;
	}
	pipeline = p_rd->compute_pipeline_create(shader);
	if (!pipeline.is_valid()) {
		set_problem("the fill pipeline wasn't made: raw velocity handed over");
		return false;
	}
	Ref<RDSamplerState> ss;
	ss.instantiate();
	ss->set_mag_filter(RenderingDevice::SAMPLER_FILTER_NEAREST);
	ss->set_min_filter(RenderingDevice::SAMPLER_FILTER_NEAREST);
	ss->set_repeat_u(RenderingDevice::SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE);
	ss->set_repeat_v(RenderingDevice::SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE);
	sampler = p_rd->sampler_create(ss);
	failed = !sampler.is_valid();
	if (failed) {
		set_problem("the fill sampler wasn't made: raw velocity handed over");
	}
	return !failed;
}

RID MotionFill::process(RenderingDevice *p_rd, const Dictionary &p_inputs) {
	RID velocity = p_inputs.get("velocity", RID());
	RID depth = p_inputs.get("depth", RID());
	RID color = p_inputs.get("color", RID());
	Vector2i size = p_inputs.get("render_size", Vector2i());
	if (!p_rd || !velocity.is_valid() || !depth.is_valid() || !color.is_valid() || size.x <= 0 || size.y <= 0 || !ensure_pipeline(p_rd)) {
		return velocity;
	}
	if (!texture.is_valid() || !p_rd->texture_is_valid(texture) || tex_w != size.x || tex_h != size.y) {
		if (uniform_set.is_valid() && p_rd->uniform_set_is_valid(uniform_set)) {
			p_rd->free_rid(uniform_set);
		}
		uniform_set = RID();
		if (texture.is_valid() && p_rd->texture_is_valid(texture)) {
			p_rd->free_rid(texture);
		}
		Ref<RDTextureFormat> tf;
		tf.instantiate();
		tf->set_format(RenderingDevice::DATA_FORMAT_R16G16_SFLOAT);
		tf->set_width(uint32_t(size.x));
		tf->set_height(uint32_t(size.y));
		tf->set_usage_bits(RenderingDevice::TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice::TEXTURE_USAGE_STORAGE_BIT);
		Ref<RDTextureView> tv;
		tv.instantiate();
		texture = p_rd->texture_create(tf, tv);
		if (reactive.is_valid() && p_rd->texture_is_valid(reactive)) {
			p_rd->free_rid(reactive);
		}
		Ref<RDTextureFormat> rf;
		rf.instantiate();
		rf->set_format(RenderingDevice::DATA_FORMAT_R8_UNORM);
		rf->set_width(uint32_t(size.x));
		rf->set_height(uint32_t(size.y));
		rf->set_usage_bits(RenderingDevice::TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice::TEXTURE_USAGE_STORAGE_BIT);
		reactive = p_rd->texture_create(rf, tv);
		tex_w = size.x;
		tex_h = size.y;
		if (!texture.is_valid() || !reactive.is_valid()) {
			tex_w = tex_h = 0;
			failed = true;
			set_problem("the filled motion vectors' texture wasn't made: raw velocity handed over");
			return velocity;
		}
	}
	// Binding 5 (depth_out): 1x1 dummy R32F in perspective (zero full-res VRAM); full-res R32F lazily in ortho.
	RID depth_out_rid;
	if (remap_ortho_depth) {
		if (!remapped_depth_.is_valid() || !p_rd->texture_is_valid(remapped_depth_) || remapped_w != size.x || remapped_h != size.y) {
			if (uniform_set.is_valid() && p_rd->uniform_set_is_valid(uniform_set)) {
				p_rd->free_rid(uniform_set);
			}
			uniform_set = RID();
			if (remapped_depth_.is_valid() && p_rd->texture_is_valid(remapped_depth_)) {
				p_rd->free_rid(remapped_depth_);
			}
			Ref<RDTextureFormat> df;
			df.instantiate();
			df->set_format(RenderingDevice::DATA_FORMAT_R32_SFLOAT);
			df->set_width(uint32_t(size.x));
			df->set_height(uint32_t(size.y));
			df->set_usage_bits(RenderingDevice::TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice::TEXTURE_USAGE_STORAGE_BIT);
			Ref<RDTextureView> dv;
			dv.instantiate();
			remapped_depth_ = p_rd->texture_create(df, dv);
			remapped_w = size.x;
			remapped_h = size.y;
			if (!remapped_depth_.is_valid()) {
				remapped_w = remapped_h = 0;
				failed = true;
				set_problem("the remapped ortho depth texture wasn't made: raw velocity handed over");
				return velocity;
			}
		}
		depth_out_rid = remapped_depth_;
	} else {
		if (remapped_depth_.is_valid()) {
			if (uniform_set.is_valid() && p_rd->uniform_set_is_valid(uniform_set)) {
				p_rd->free_rid(uniform_set);
			}
			uniform_set = RID();
			if (p_rd->texture_is_valid(remapped_depth_)) {
				p_rd->free_rid(remapped_depth_);
			}
			remapped_depth_ = RID();
			remapped_w = remapped_h = 0;
		}
		if (!dummy_depth.is_valid() || !p_rd->texture_is_valid(dummy_depth)) {
			Ref<RDTextureFormat> df;
			df.instantiate();
			df->set_format(RenderingDevice::DATA_FORMAT_R32_SFLOAT);
			df->set_width(1);
			df->set_height(1);
			df->set_usage_bits(RenderingDevice::TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice::TEXTURE_USAGE_STORAGE_BIT);
			Ref<RDTextureView> dv;
			dv.instantiate();
			dummy_depth = p_rd->texture_create(df, dv);
			if (!dummy_depth.is_valid()) {
				failed = true;
				set_problem("the dummy depth texture wasn't made: raw velocity handed over");
				return velocity;
			}
		}
		depth_out_rid = dummy_depth;
	}
	// Godot's buffers are remade on resize (and the uniform set freed with them): a new set when any changed.
	if (!uniform_set.is_valid() || !p_rd->uniform_set_is_valid(uniform_set) || set_depth != depth || set_velocity != velocity || set_texture != texture || set_color != color || set_depth_out != depth_out_rid) {
		if (uniform_set.is_valid() && p_rd->uniform_set_is_valid(uniform_set)) {
			p_rd->free_rid(uniform_set);
		}
		Ref<RDUniform> u_depth;
		u_depth.instantiate();
		u_depth->set_uniform_type(RenderingDevice::UNIFORM_TYPE_SAMPLER_WITH_TEXTURE);
		u_depth->set_binding(0);
		u_depth->add_id(sampler);
		u_depth->add_id(depth);
		Ref<RDUniform> u_velocity;
		u_velocity.instantiate();
		u_velocity->set_uniform_type(RenderingDevice::UNIFORM_TYPE_SAMPLER_WITH_TEXTURE);
		u_velocity->set_binding(1);
		u_velocity->add_id(sampler);
		u_velocity->add_id(velocity);
		Ref<RDUniform> u_out;
		u_out.instantiate();
		u_out->set_uniform_type(RenderingDevice::UNIFORM_TYPE_IMAGE);
		u_out->set_binding(2);
		u_out->add_id(texture);
		Ref<RDUniform> u_color;
		u_color.instantiate();
		u_color->set_uniform_type(RenderingDevice::UNIFORM_TYPE_SAMPLER_WITH_TEXTURE);
		u_color->set_binding(3);
		u_color->add_id(sampler);
		u_color->add_id(color);
		Ref<RDUniform> u_react;
		u_react.instantiate();
		u_react->set_uniform_type(RenderingDevice::UNIFORM_TYPE_IMAGE);
		u_react->set_binding(4);
		u_react->add_id(reactive);
		Ref<RDUniform> u_depth_out;
		u_depth_out.instantiate();
		u_depth_out->set_uniform_type(RenderingDevice::UNIFORM_TYPE_IMAGE);
		u_depth_out->set_binding(5);
		u_depth_out->add_id(depth_out_rid);
		TypedArray<Ref<RDUniform>> uniforms;
		uniforms.push_back(u_depth);
		uniforms.push_back(u_velocity);
		uniforms.push_back(u_out);
		uniforms.push_back(u_color);
		uniforms.push_back(u_react);
		uniforms.push_back(u_depth_out);
		uniform_set = p_rd->uniform_set_create(uniforms, shader, 0);
		set_depth = depth;
		set_velocity = velocity;
		set_texture = texture;
		set_color = color;
		set_depth_out = depth_out_rid;
		if (!uniform_set.is_valid()) {
			failed = true;
			set_problem("the fill pass's inputs couldn't be bound: raw velocity handed over");
			return velocity;
		}
	}
	FillPush push = {};
	Projection reprojection = p_inputs.get("reprojection", Projection());
	for (int i = 0; i < 4; i++) {
		for (int j = 0; j < 4; j++) {
			push.reprojection[i * 4 + j] = float(reprojection.columns[i][j]); // Column-major, as GLSL's mat4.
		}
	}
	push.resolution[0] = float(size.x);
	push.resolution[1] = float(size.y);
	push.pad[0] = reactive_max;
	push.pad[1] = write_reactive ? 1.0f : 0.0f;
	push.z_near = float(p_inputs.get("z_near", 0.05));
	push.z_far = float(p_inputs.get("z_far", 4000.0));
	push.remap_ortho_depth = remap_ortho_depth ? 1.0f : 0.0f;
	push._pad2 = 0.0f;
	PackedByteArray bytes;
	bytes.resize(sizeof(FillPush));
	memcpy(bytes.ptrw(), &push, sizeof(FillPush));

	const int64_t list = p_rd->compute_list_begin();
	p_rd->compute_list_bind_compute_pipeline(list, pipeline);
	p_rd->compute_list_bind_uniform_set(list, uniform_set, 0);
	p_rd->compute_list_set_push_constant(list, bytes, uint32_t(bytes.size()));
	p_rd->compute_list_dispatch(list, uint32_t((size.x + 7) / 8), uint32_t((size.y + 7) / 8), 1);
	p_rd->compute_list_end();
	passes_++;
	return texture;
}

// On the render thread: the GPU objects (the RenderingDevice defers the real frees past frames in flight).
static void free_fill_rids(const Array &p_rids) {
	RenderingServer *rs = RenderingServer::get_singleton();
	RenderingDevice *rd = rs ? rs->get_rendering_device() : nullptr;
	if (!rd || p_rids.size() < 8) {
		return;
	}
	const RID set = p_rids[0], texture = p_rids[1], pipeline = p_rids[2], sampler = p_rids[3], shader = p_rids[4];
	const RID reactive = p_rids[5], remapped_depth = p_rids[6], dummy_depth = p_rids[7];
	if (set.is_valid() && rd->uniform_set_is_valid(set)) {
		rd->free_rid(set);
	}
	if (remapped_depth.is_valid() && rd->texture_is_valid(remapped_depth)) {
		rd->free_rid(remapped_depth);
	}
	if (dummy_depth.is_valid() && rd->texture_is_valid(dummy_depth)) {
		rd->free_rid(dummy_depth);
	}
	if (reactive.is_valid() && rd->texture_is_valid(reactive)) {
		rd->free_rid(reactive);
	}
	if (texture.is_valid() && rd->texture_is_valid(texture)) {
		rd->free_rid(texture);
	}
	if (pipeline.is_valid() && rd->compute_pipeline_is_valid(pipeline)) {
		rd->free_rid(pipeline);
	}
	if (sampler.is_valid()) {
		rd->free_rid(sampler);
	}
	if (shader.is_valid()) {
		rd->free_rid(shader);
	}
}

void MotionFill::release() {
	if (!shader.is_valid() && !texture.is_valid() && !sampler.is_valid() && !remapped_depth_.is_valid() && !dummy_depth.is_valid()) {
		return;
	}
	Array rids;
	rids.push_back(uniform_set);
	rids.push_back(texture);
	rids.push_back(pipeline);
	rids.push_back(sampler);
	rids.push_back(shader);
	rids.push_back(reactive);
	rids.push_back(remapped_depth_);
	rids.push_back(dummy_depth);
	uniform_set = texture = pipeline = sampler = shader = reactive = remapped_depth_ = dummy_depth = RID();
	set_depth = set_velocity = set_texture = set_color = set_depth_out = RID();
	tex_w = tex_h = 0;
	remapped_w = remapped_h = 0;
	failed = false;
	RenderingServer *rs = RenderingServer::get_singleton();
	if (rs) {
		rs->call_on_render_thread(callable_mp_static(&free_fill_rids).bind(rids));
	}
}

MotionFill::~MotionFill() {
	release();
}

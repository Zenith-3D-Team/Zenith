#include "native_sampler.h"

#include <chrono>
#include <cstdio>

#if defined(_WIN32) && defined(_M_X64)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#endif

namespace belt_sampler {

#if defined(_WIN32) && defined(_M_X64)
static uint64_t module_base(uint64_t &size) {
	HMODULE m = nullptr;
	GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
			reinterpret_cast<LPCSTR>(&module_base), &m);
	const auto *dos = reinterpret_cast<const IMAGE_DOS_HEADER *>(m);
	const auto *nt = reinterpret_cast<const IMAGE_NT_HEADERS64 *>(reinterpret_cast<const uint8_t *>(m) + dos->e_lfanew);
	size = nt->OptionalHeader.SizeOfImage;
	return uint64_t(m);
}
#endif

void Sampler::start(void *thread, const std::string &path, int period_us, int depth) {
#if defined(_WIN32) && defined(_M_X64)
	stop();
	stop_.store(false);
	HANDLE h = static_cast<HANDLE>(thread);
	th_ = std::thread([this, h, path, period_us, depth]() {
		uint64_t size = 0;
		const uint64_t base = module_base(size);
		FILE *f = std::fopen(path.c_str(), "ab");
		if (!f) {
			return;
		}
		std::fprintf(f, "# base %llx size %llx period_us %d\n", (unsigned long long)base, (unsigned long long)size, period_us);
		uint64_t pcs[64];
		int npc = 0;
		const int dmax = depth < 64 ? depth : 64;
		auto last_flush = std::chrono::steady_clock::now();
		while (!stop_.load()) {
			std::this_thread::sleep_for(std::chrono::microseconds(period_us));
			if (SuspendThread(h) == DWORD(-1)) {
				break;
			}
			CONTEXT ctx;
			ctx.ContextFlags = CONTEXT_FULL;
			npc = 0; // (nothing allocated while the thread is suspended: it may hold the heap's lock)
			if (GetThreadContext(h, &ctx)) {
				for (int d = 0; d < dmax && ctx.Rip != 0; ++d) {
					pcs[npc++] = ctx.Rip;
					DWORD64 img = 0;
					PRUNTIME_FUNCTION fn = RtlLookupFunctionEntry(ctx.Rip, &img, nullptr);
					if (!fn) {
						// a leaf function: the return address is at [rsp]
						ctx.Rip = *reinterpret_cast<DWORD64 *>(ctx.Rsp);
						ctx.Rsp += 8;
						continue;
					}
					void *hd = nullptr;
					DWORD64 ef = 0;
					RtlVirtualUnwind(UNW_FLAG_NHANDLER, img, ctx.Rip, fn, &ctx, &hd, &ef, nullptr);
				}
			}
			ResumeThread(h);
			std::fprintf(f, "%d", npc);
			for (int q = 0; q < npc; ++q) {
				const uint64_t pc = pcs[q];
				std::fprintf(f, " %llx", (unsigned long long)(pc >= base && pc < base + size ? pc - base : 0));
			}
			std::fputc('\n', f);
			const auto now = std::chrono::steady_clock::now();
			if (now - last_flush > std::chrono::seconds(1)) {
				std::fflush(f);
				last_flush = now;
			}
		}
		std::fclose(f);
	});
#else
	(void)thread;
	(void)path;
	(void)period_us;
	(void)depth;
#endif
}

void Sampler::stop() {
	stop_.store(true);
	if (th_.joinable()) {
		th_.join();
	}
}

} // namespace belt_sampler

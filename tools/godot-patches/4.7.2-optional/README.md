# Godot 4.7.2 optional patches

Patches to Godot `4.7.2-stable` that are **not** in Zenith's template by default: `tools/godot/build_template.ps1`
applies them only when asked (`-Optional 0005`, or the file name), after every patch in
[`../4.7.2/`](../4.7.2/README.md), and builds into an out folder of its own (`out\4.7.2-clang-0005\` for 0005), so
the default template (`out\4.7.2-clang\`) is never overwritten. `BUILD.txt`'s first line names them, so a package
exported with such a template says so in `BUILD.json`'s `template`. Each is MIT-licensed like Godot, Zenith's own
work, and says at its top what it does. A patch moves to `../4.7.2/` only once it has been measured and the owner
says so; moving one into the default template would also need a runtime switch (a project setting or command-line
flag that restores stock behaviour), as the repo keeps the old behaviour behind a switch.

| Patch | Lines (+/-) | What and why | Why optional |
| --- | --- | --- | --- |
| `0005-pump-takes-no-tasks.patch` | +11 / -1, `core/object/worker_thread_pool.cpp` | In `WorkerThreadPool::_wait_collaboratively`, a pump task that yields (the separate render thread between flushes, `RenderingServerDefault::_thread_loop`) takes no **low-priority** task (model reads, far merges) and passes the wake-up on, as it already does for pump tasks; high-priority tasks (shader/pipeline compiles, a waiter's group tasks) it still helps with. Only at `RUNLEVEL_NORMAL`: at quit it takes tasks as stock, so it can report idle. `_notify_threads`' second round doesn't wake it for a task it would refuse. Without it the render thread can pick up a 50-300 ms pool task and hold every draw until it returns (read from the source, plan `walk-stutter-rd2` section 3). Godot keeps one thread with no pump task free, so the refused tasks still run | Not measured yet (A/B with `tools/bench/walk_bench.py --exe`); it changes the engine's scheduling for every project built with it, and has no runtime switch |

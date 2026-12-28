# MPSGraph

In the runtimes from iOS 26.5, MPSGraph can't run on the Simulator's Metal device: an app aborts on its first graph, in
Simulator.app too. The mps module (`app/mps/mps.m`) works around three bugs. iOS 18.5 needs none of it. `MPS_DISABLE=1` shows the
original behavior, `build/tests/mpstest` is the test.

1. **The device descriptor has no architecture.** `-[MPSGraphDeviceDescriptor initWithMPSGraphDevice:]` puts a nil `_architecture`
   into an array. The module returns `-initMetalDeviceWithGPUCoreCount:-1 architecture:@"h13g"` instead. The name matters: graphs
   are compiled for `@"applegpu_g" + [architecture substringFromIndex:1]`, and `h17…` turns on the M5's matrix units, which the
   Simulator's shader compiler may not know. `-hasANE` returns NO.
2. **Shared heaps.** `MemrefBufferizer::createMemrefHeap` makes a shared heap, and `MTLSimDevice` makes only private ones. The
   heap is made private when a MetalPerformanceShaders framework asks, and so is what is placed in it. Otherwise the Mac's Metal
   asserts, **which takes SimRun and every app down**. Only the GPU touches these intermediates. An app's own shared heap still
   asserts.
3. **The platform.** From iOS 27.3 `getCurrentDeploymentPlatform()` asserts on `PLATFORM_IOSSIMULATOR`. `dyld_get_active_platform`
   answers iOS when one of these frameworks asks.

MPSGraph and Metal's driver are often loaded late, and dyld's callback can come before their classes are registered. So the heaps
are also patched when the first MPSGraph device is made.

## Core ML on the GPU

Core ML with `MLComputeUnitsCPUAndGPU` doesn't go through this, and can be wrong in the Simulator, where SimRun gives the same
numbers. A separation model with features up to ±226 returns zeros, and with ±0.1 agrees with the CPU, which points at an overflow
in the Simulator's GPU backend. Apps should use `MLComputeUnitsCPUOnly` when `TARGET_OS_SIMULATOR`. Its GPU outputs are padded, so
read them by `strides`.

# MotionHeat

Builds a 3D model of a room, with its heat on top, from an iPhone and the MotionHeat board (ESP32-S3 with an AMG8833 8x8 heat sensor) clipped to it.
The board streams its 64 temperatures over Bluetooth. ARKit supplies the phone's position. Distances come from the LiDAR scanner where there is one; on other iPhones a depth model judges them from the camera's picture, and they are scaled to the points and flat surfaces ARKit tracks. Nothing is uploaded.

- `Core/` plain Swift: packet decoding, sensor optics, the room model (shape, picture and heat), depth scaling, file formats, a simulated room. Also builds and tests on Linux.
- `App/` SwiftUI, ARKit, SceneKit, Core ML, CoreBluetooth. Run with `-demo` to use the simulated room.
- `Tests/` decode a packet made by the firmware's own struct, and check finished rooms against the simulated room's real shape, colours and temperatures.
- `Tools/judge/` runs the app's own camera-only path (picture, depth model, metres) on a Mac and compares it with the simulated room. The simulator on Intel Macs gets the model's arithmetic wrong, so it can't be checked there.
- `fetch-model.sh` downloads the depth model, checks it and compiles it. Run it before `xcodegen generate`; the model itself is not in this repository.

Finished rooms can be shared as GLB (Windows, Blender, web), USDZ (iPhone, Mac), a picture or a table of temperatures.

Every push to the `motionheat` branch builds an unsigned `MotionHeat.ipa` on a GitHub Mac. Install it with Sideloadly.

Depth model: [Depth Anything V2 Small](https://huggingface.co/apple/coreml-depth-anything-v2-small), Core ML version by Apple, Apache License 2.0.

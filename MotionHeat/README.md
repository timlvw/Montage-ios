# MotionHeat

Heat maps a room with an iPhone and the MotionHeat board (ESP32-S3 with an AMG8833 8x8 heat sensor) clipped to it.
The board streams its 64 temperatures over Bluetooth; ARKit supplies the phone's position and the surfaces around it; the app paints one onto the other.

- `Core/` plain Swift: packet decoding, sensor optics, the map itself, file format, a simulated room. Also builds and tests on Linux.
- `App/` SwiftUI, ARKit, SceneKit, CoreBluetooth. Run with `-demo` to use the simulated room.
- `Tests/` decode a packet made by the firmware's own struct, and check finished maps against the simulated room's real temperatures.

Every push to the `motionheat` branch builds an unsigned `MotionHeat.ipa` on a GitHub Mac. Install it with Sideloadly.

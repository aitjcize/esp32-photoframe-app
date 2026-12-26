# Wake a sleeping frame over Bluetooth

A sleeping frame with a Bluetooth radio shows a Bluetooth icon and **Asleep,
tap to wake** in **Frames**. Tap it: the app wakes the frame, waits for its WiFi
and opens it. The phone must be near the frame and on its network.

If an open frame has fallen asleep, displaying, uploading, saving a setting or
anything else you ask of it wakes it first. Cancelling the wake sends nothing
and keeps an edited image open. The app's own refreshes let the frame sleep.

Android finds the radio by its address. iOS hides addresses: the app finds a
built-in radio by the name the frame reports. For a module you wired, tap
**Scan nearby** the first time and pick it. The phone remembers a radio once
it has taken a wake signal. If the wrong frame woke, scan again.

A Bloomin8 Canvas 13.3" Gen 2 has the radio built in and needs no setup:
connect to it once while it is awake. Other supported boards need a Newbit
module, which must stay powered while the frame sleeps.

- **XY-MBO26A (pulse)** — The app writes 01 then 00 to IO1 (service F000,
  characteristic F001) about 100 ms apart and retries a failed release.
- **XY-MBO6BA (LINK)** — The app connects for about 200 ms and disconnects
  without writing any data. Any connection can trigger wake. Verify that
  LINK is low when idle and high when connected on your module revision.

1. Check your wiring. A dedicated GPIO uses active high. Sharing the Wake
   button requires **hardware inversion and a pulse limiter**. A five-second
   hold can reset WiFi. Software alone cannot guarantee release.
2. While the frame is awake, connect over WiFi and open **Settings → Power →
   Bluetooth wake**. This appears only when the firmware reports supported
   pins. Choose the module (older firmware supports only the XY-MBO26A),
   select the connected pin and enable wake. Changing the module type
   clears the previous address and phone selection. Optionally enter the
   module MAC address, such as `AA:BB:CC:DD:EE:FF`, then save.
3. Tap the frame in **Frames** once it sleeps. Without a configured MAC
   address, pick the module from a scan as on iOS. If several look alike,
   power off the others first. Reconnect while awake to pick up settings
   changed elsewhere. Remove the saved frame to clear the phone's choice.

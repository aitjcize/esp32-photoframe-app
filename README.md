<h1 align="center">
  <img src="assets/icon.png" alt="" width="96"><br>
  ESP Frame
</h1>

<p align="center">
  <strong>The iPhone and Android app for ESP32 PhotoFrame.</strong>
</p>

<p align="center">
  <a href="https://apps.apple.com/tw/app/esp-frame/id6762510995?l=en-GB"><strong>App Store</strong></a> ·
  <a href="https://play.google.com/store/apps/details?id=com.aitjcize.espframe"><strong>Google Play</strong></a> ·
  <a href="https://github.com/aitjcize/esp32-photoframe"><strong>Main project</strong></a> ·
  <a href="https://aitjcize.github.io/esp32-photoframe/"><strong>Website</strong></a> ·
  <a href="https://github.com/aitjcize/esp32-photoframe-server"><strong>Server</strong></a>
</p>

---

ESP Frame looks after your e-paper photo frames from your phone. See what each one is showing, send it a photo you just took, and choose where its next pictures come from. It works with every frame that runs the [ESP32 PhotoFrame](https://github.com/aitjcize/esp32-photoframe) firmware.

![The app's Frames, Photos and Edit photo screens](docs/feature_graphic.png)

## What it does

- **Sets up new frames.** Pick the frame, scan the code on its screen and choose your WiFi.
- **Shows all your frames** with the pictures on them, and finds new ones on your network.
- **Sends photos.** Crop them, adjust the colors and see how they will look on e-paper before they go.
- **Creates pictures with AI** from your description, with your own OpenAI or Google Gemini key.
- **Changes the settings**, from rotation schedules to firmware updates.
- **Wakes sleeping frames** over Bluetooth, on [frames that support it](docs/BLUETOOTH_WAKE.md).

### With a PhotoFrame server

The app needs no server. If you run the [PhotoFrame server](https://github.com/aitjcize/esp32-photoframe-server) (v2.0.0 or later), you can also browse its photos from Google Photos, Immich, Synology and others, choose what each frame shows, and change the settings of sleeping frames. From v2.3.0 on, the server also has [pages](https://github.com/aitjcize/esp32-photoframe-server#pages) with the date, weather, calendar and Home Assistant widgets, which you can edit in the app. When your phone reaches the server but not the frames, for example over a VPN, the app talks to the frames through the server (needs a server newer than v2.0.0).

## Download

| Phone | Get it from | Price |
| --- | --- | --- |
| **iPhone** | [App Store](https://apps.apple.com/tw/app/esp-frame/id6762510995?l=en-GB) | USD 2.99, which helps cover Apple's yearly USD 99 developer fee |
| **Android** | [Google Play](https://play.google.com/store/apps/details?id=com.aitjcize.espframe) | Free. For early versions, join the [testers' group](https://groups.google.com/g/esp32-photoframe-app-testers) |

## Set up a frame

1. Install the [firmware](https://github.com/aitjcize/esp32-photoframe#getting-started) on the frame.
2. In the app, tap **+** in **Frames** and allow Bluetooth.
3. Pick your frame and scan the **Scan to connect WiFi** code on its screen.
4. Choose your WiFi. Without one, keep the frame in hotspot mode.

No Bluetooth, or an older frame? Use the frame's setup hotspot instead. On Android, the app lists hotspots nearby. On iPhone, scan the code with the Camera app, join the network and return to ESP Frame. **Use WiFi hotspot instead** switches over by hand.

## Part of ESP32 PhotoFrame

| Project | What it is |
| --- | --- |
| [**ESP32 PhotoFrame**](https://github.com/aitjcize/esp32-photoframe) | The firmware for your frame. **Start here**, and if you like the project, [give it a star](https://github.com/aitjcize/esp32-photoframe) |
| [**PhotoFrame server**](https://github.com/aitjcize/esp32-photoframe-server) | Brings in photos from Google Photos, Immich, Synology and more |
| [**Home Assistant integration**](https://github.com/aitjcize/ha-esp32-photoframe) | Control the frames from Home Assistant and show its cameras on them |

Want to build the app or change it? See [CONTRIBUTING.md](CONTRIBUTING.md).

## Privacy

[Privacy policy](https://aitjcize.github.io/esp32-photoframe-app/privacy-policy.html)

## License

MIT. See [LICENSE](LICENSE).

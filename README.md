<h1><img src="docs/icon.webp" width="40" align="top" alt=""> Hevi</h1>

Type English and Vietnamese with your voice, in any app. Hold a key, talk, let go: the text appears at the cursor.

![Hevi: type English and Vietnamese with your voice. Free for macOS and Windows.](docs/social-image.webp)

**Download:** [macOS](https://github.com/rilwis/hevi/releases/latest/download/Hevi.dmg) · [Windows](https://github.com/rilwis/hevi/releases/latest/download/Hevi.exe)

- Free and very small: the download is 0.5 MB on a Mac and 1.3 MB on Windows.
- Understands English words inside Vietnamese sentences and adds punctuation.
- Works offline and free, with speech recognition on your own computer.
- Or uses your own OpenAI or ElevenLabs key, for the best accuracy. Hevi has no server and collects nothing.

## Install

### macOS

You need macOS 13 or later and an Apple Silicon chip (M1 or later). It doesn't run on Intel Macs.

1. Download [**Hevi.dmg**](https://github.com/rilwis/hevi/releases/latest/download/Hevi.dmg) and open it.
2. Drag **Hevi** onto **Applications**, then open it from there.
3. Hevi is not notarized by Apple, so macOS blocks it the first time. Click **Done**, go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to Hevi. You only do this once.
4. Choose **On This Mac** or **Cloud** (see [below](#on-your-computer-or-in-the-cloud)) and allow the **Microphone**.
5. Turn on **Hevi** in **System Settings → Privacy & Security → Accessibility**. Hevi needs this to see the hotkey and to paste into other apps.

### Windows

You need 64-bit Windows 10 or 11, and a keyboard with a Right Ctrl key.

1. Download [**Hevi.exe**](https://github.com/rilwis/hevi/releases/latest/download/Hevi.exe). There is nothing to install.
2. Move it to a folder of your own, such as **Documents**, so it can update itself, and open it.
3. The app has no paid certificate, so Windows may show a blue warning the first time. Click **More info**, then **Run anyway**.
4. Choose **On this computer** or **In the cloud** (see [below](#on-your-computer-or-in-the-cloud)). Hevi then lives in the notification area, at the bottom right of the screen. If you don't see the microphone, click **^**.

### Updates

Hevi keeps itself up to date. It checks GitHub for a new version when it starts and then once a day, downloads it in the background and checks its signature. The new version is installed when you quit, or after Hevi has been left unused for 30 minutes.

## On your computer or in the cloud

Hevi can turn speech into text in two ways. To change it, click the microphone, then **Speech Recognition**.

| | On your computer | Cloud |
|---|---|---|
| Price | Free | About $3 a month for 30 minutes a day, or free with a little use of ElevenLabs |
| Works offline | Yes, after one 76 MB download | No |
| Your voice | Never leaves your computer | Goes to OpenAI or ElevenLabs |
| Wrong words in our Vietnamese test | About 10 in 100 | 1 to 2 in 100 |

Recognition on your computer makes most of its mistakes with English words inside Vietnamese sentences. It sees by itself whether you speak Vietnamese or English. It uses [TinyASR](https://github.com/dkaraush/tinyasr) by Telegram. **Delete Downloaded Model** in the same menu frees the space.

On Windows it needs a processor with AVX2: most Intel ones since 2013 and AMD ones since 2015.

## Get an API key

For the cloud you need one of these:

| | OpenAI | ElevenLabs |
|---|---|---|
| Where | [platform.openai.com/api-keys](https://platform.openai.com/api-keys) | [elevenlabs.io](https://elevenlabs.io) → Developers → API Keys, with *Speech to Text* allowed |
| Vietnamese | Very good | Best, above all with English words mixed in |
| Price, about | $0.003 per minute | $0.0035 per minute. The free plan has 10,000 credits a month |

The free plan of ElevenLabs, with 10,000 credits every month, is enough for light personal use. Talking 30 minutes a day costs about $3 a month. Hevi sees which key it is. To change it, click the microphone, then **Speech Recognition → API Key…**. The key is kept in Keychain on a Mac and in Credential Manager on Windows.

## Use

The key is **Right Option** on a Mac and **Right Ctrl** on Windows.

- **Hold it**, talk, and **let go**. The text is typed at the cursor.
- **Press it twice quickly** to record hands-free. **Press it once more** to stop.
- The icon turns red while recording, shows dots while your speech becomes text, and a warning sign after an error. Click it to read the error.
- No connection? Click the icon, then **Retry Last Recording**. You don't have to say it again.

Hevi pastes through the clipboard, then puts back what you had there.

## Questions

**Nothing happens on a Mac?** Check that Hevi is on in the Accessibility list. If it is, turn it off and on again.

**It can't record on Windows?** Go to **Settings → Privacy & security → Microphone** and turn on *Let desktop apps access your microphone*.

**It can't paste into one Windows app?** That app runs as administrator. Run Hevi as administrator too.

**Where does my voice go?** With recognition on your computer, nowhere. With the cloud, straight from your computer to OpenAI or ElevenLabs, whichever key you use, and nowhere else. The last recording stays on your computer for **Retry Last Recording**.

## License

Hevi is free software under the [GNU General Public License v3.0](LICENSE). It contains [TinyASR](https://github.com/dkaraush/tinyasr), under the Apache License 2.0; the models it downloads have the same license, except Silero VAD (MIT).

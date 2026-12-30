<img src="design/Tape-app-icon.svg" width="112" alt="Tape app icon">

# Tape

Tape records calls and transcribes them on your Mac or Windows PC. After a call, listen to short clips to check who said what. You can connect a language model to turn the transcript into meeting notes. No Tape account is required.

[Русский](README.md) · [Website](https://tape.makeitbeta.ru/en/) · [Releases](https://github.com/region23/tape/releases) · [Language settings](#language-settings)

**Tape 0.1.4 has a Russian interface.** The images below preview the English interface in development. The [step-by-step guide](https://tape.makeitbeta.ru/en/transcribe/) shows how to use the current release.

<img src="site/en/meetings.png" width="700" alt="English interface preview of the Tape meeting library, showing the status of each transcript, speaker review and summary">

## Install

On an Apple silicon Mac running macOS 26 or later, use [Homebrew](https://brew.sh/).

```sh
brew install --cask region23/tap/tape
```

On Windows 11 x64, use [Scoop](https://scoop.sh/) with Git installed.

```powershell
scoop bucket add region23 https://github.com/region23/scoop-bucket
scoop install region23/tape
```

To update, run `brew update && brew upgrade --cask tape` on macOS or `scoop update tape` on Windows.

## Try it

For an English recording, first open **Настройки → ИИ и речь** (Settings → AI & speech), choose **TinyASR / English** and click **Сохранить** (Save). Version 0.1.4 defaults to Russian.

1. Click the cassette in the Mac menu bar or Windows notification area. To try Tape without recording a call, choose **Import** («Импорт…») and select a sample audio or video file you own.
2. To record a call, check microphone and app audio access under **Settings → Privacy** («Настройки → Приватность»). On Windows, select the calling app under **Recording** («Запись»). Get everyone's consent, then choose **Record** («Записать…»). On Mac, you can also turn on call detection so Tape asks before recording.
3. After transcription, play a short clip for each speaker and enter their name. Check the names before generating a summary. You can skip this step or correct the names later.

Each meeting gets a folder under `Documents/Tape` by default. Play the MP3 in your audio player and open the timestamped Markdown transcript in any text editor. Summaries are also saved as Markdown.

<img src="site/en/meeting.png" width="700" alt="English interface preview of meeting details with audio playback, transcript, speakers and summary">

## Language settings

Tape 0.1.4 transcribes both English and Russian. To get an English summary, edit the prompt under **AI & speech** («ИИ и речь») and ask the model to write in English.

In the development build, **Settings → General → Interface language** follows your system by default. Choose English or Russian to override it. Under **AI & speech → Summary prompt → Summary language**, you can ask for notes in the meeting language, English or Russian independently of the interface. Check the [release notes](https://github.com/region23/tape/releases) for availability in packaged builds.

## Optional summaries

Under **AI & speech**, enter the base URL of an OpenAI-compatible server, add a key if required, refresh the model list and select a text model. You can run a model on your computer with oMLX, Ollama or LM Studio. Recording and transcription work without a language model.

If you choose a remote server, Tape asks for permission to send it your prompt and transcript, including timestamps and any speaker names. Audio stays on your computer. Check the provider's data policy before sharing a transcript.

## Before recording

- Tape captures audio from the entire selected app. For a browser, that includes every tab.
- Muting your microphone in the call leaves Tape's microphone recording active. **Pause Tape** to stop recording both sides.
- This is an early release tested mostly on synthetic speech. Verify names, technical terms and speaker assignments against the audio. Similar voices can be grouped together.
- Automatic call detection and calendar integration are available on Mac only.

## Development

Tape uses [Blood](https://github.com/anomalyco/blood) 0.0.26 with small native adapters in Objective-C and C. The technical guides are in Russian.

[Build and test](docs/build.md) · [Verification results](docs/verification.md) · [Audio capture](docs/capture.md) · [Call detection](docs/auto.md) · [Speech](docs/speech.md) · [Summaries](docs/llm.md) · [Storage](docs/library.md) · [Windows](docs/windows.md) · [Releases](docs/release.md)

Tape is distributed under the [MIT license](LICENSE). Models and libraries have [separate licenses](THIRD_PARTY.md).

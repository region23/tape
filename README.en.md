<img src="design/Tape-app-icon.svg" width="112" alt="Tape app icon">

# Tape

Tape records calls and transcribes them on macOS, Windows and [Linux](docs/linux.md) (experimental). After a call, listen to short clips to check who said what. You can connect a language model to turn the transcript into meeting notes. No Tape account is required.

[Русский](README.md) · [Website](https://tape.makeitbeta.ru/en/) · [Releases](https://github.com/region23/tape/releases) · [Language settings](#language-settings)

<img src="site/en/meetings.png" width="700" alt="Tape meeting library showing the status of each transcript, speaker review and summary">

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

On **Linux** (x86-64 or ARM64), [set up Flatpak](https://flatpak.org/setup/). Open [tape.flatpakref](https://tape.makeitbeta.ru/tape.flatpakref) in your software center or run the commands below. The app and its updates come from Tape’s signed repository. Flatpak gets the GNOME 51 runtime from Flathub.

```sh
flatpak install --user https://tape.makeitbeta.ru/tape.flatpakref
flatpak run io.github.region23.Tape
```

On **Ubuntu 24.04** (x86-64 or ARM64), you can also use APT. Add the [signed Tape APT repository](https://github.com/region23/apt) and install Tape. The source file includes its public signing key.

```sh
wget -qO tape.sources https://tape.makeitbeta.ru/tape.sources &&
sudo install -m 644 tape.sources /etc/apt/sources.list.d/ &&
sudo apt update && sudo apt install tape-recorder
```

**A fresh installation of Tape needs an internet connection on first launch.** Tape automatically downloads six core files from [Tape Models](https://github.com/region23/tape-models/releases/tag/models-2), about 76 MiB in total. In **Settings → Models**, one progress bar tracks the entire pack. Once it shows **Installed**, you can transcribe meetings offline. Upgrading from 0.2.0 reuses verified files.

To update the Flatpak, quit Tape and run `flatpak update io.github.region23.Tape`. If you installed Tape through APT, it updates with your other Ubuntu packages. [Linux installation and build instructions in Russian](docs/linux.md).

To update Tape on macOS and Windows, open **Settings → About → Updates**. Click the copy icon at the right end of the command field and quit Tape from the cassette menu. Paste the command into your terminal. On macOS, run `brew update && brew upgrade --cask tape`. On Windows, run `scoop update` followed by `scoop update tape` in PowerShell.

## Try it

1. Click the cassette in the Mac menu bar or Windows notification area. On Linux, open the Tape window. To try Tape without recording a call, choose **Import…** and select a sample audio or video file you own. The [step-by-step guide](https://tape.makeitbeta.ru/en/transcribe/) walks you through an import.
2. To record a call, check microphone and app audio access under **Settings → Privacy**. On Windows, select the calling app under **Recording**. Get everyone's consent, then choose **Record…**. On Linux, choose the playing stream for your call and confirm. On Mac and Linux, you can turn on **Auto-record meetings** under **Recording**. Tape asks before each recording.
3. After transcription, play a short clip for each speaker and enter their name. Check the names before generating a summary. You can skip this step or correct the names later.

**Settings → Speakers** lists confirmed names from your meetings folder. Click a name to open the last meeting where you used it. Saving a voice profile for future suggestions is a separate step that requires the speaker’s explicit consent.

Open **Settings → Models** to check for updates, review disk usage or remove optional models. You can also reach this page from **Speakers**. Tape downloads **Nemotron 3 Q8** for speaker diarization or **ReDimNet2 B2** for voice profiles when you enable the model.

Each meeting gets a folder under `Documents/Tape` by default. The Flatpak uses `~/.var/app/io.github.region23.Tape/data/tape/meetings`. Open **Settings → General → Meetings folder** to view the current folder or choose another one. Play the MP3 in your audio player and open the timestamped Markdown transcript in any text editor. Summaries are also saved as Markdown.

<img src="site/en/meeting.png" width="700" alt="Meeting details with audio playback, transcript, speakers and summary">

## Language settings

Tape lets you choose the interface, speech recognition and summary languages independently.

- **Settings → General → Interface language** follows your system by default. Choose **English** or **Русский**, or switch back to **System default**.
- **AI & speech → Speech recognition** offers **Auto · Russian, English, Ukrainian**. Tape uses pauses to split speech into segments. On your computer, TinyLID identifies the language of each segment and TinyASR transcribes it once in that language. For meetings in one language, you can select it manually.
- **AI & speech → Summary prompt… → Summary language** defaults to **Meeting language**, which asks the model to follow the transcript. To get English notes from a Russian meeting, select **English** and click **Save**. The built-in prompt follows the interface language. Tape keeps your custom prompt intact when you switch.

New installations use **Auto**. If you used the old two-pass setting, updating Tape switches it to **Auto**. If you selected Russian, English or Ukrainian manually, Tape keeps your choice.

**Tape 0.2.1** uses [TinyASR-RU-IT v2 by alesha-pro](docs/speech.md) for all three languages. The model was fine-tuned for conversational Russian mixed with English technical terms. It runs on your computer without a separate server.

## Optional summaries

Under **AI & speech**, enter the base URL of an OpenAI-compatible server, add a key if required, refresh the model list, select a text model and click **Save**. You can run a model on your computer with oMLX, Ollama or LM Studio. Recording and transcription work without a language model.

If you choose a remote server, Tape asks for permission to send it your prompt and transcript, including timestamps and any speaker names. Audio stays on your computer. Check the provider's data policy before sharing a transcript.

## Before recording

- On macOS and Windows, Tape records the whole app, including every browser tab. On Linux, Tape captures one selected stream using PulseAudio or PipeWire with `pipewire-pulse`. That stream may include several tabs.
- Muting your microphone in the call leaves Tape's microphone recording active. **Pause Tape** to stop recording both sides.
- **Auto** can misidentify the language of very short replies or phrases where someone switches languages mid-sentence.
- This is an early release tested mostly on synthetic speech. Verify names, technical terms and speaker assignments against the audio. Similar voices can be grouped together.
- On Linux, browser calls need a stream marked as a call. If no prompt appears, select the stream manually. Turn on **Find calendar event after recording** under **Privacy** to match recorded meetings with selected Evolution Data Server calendars.
- In Flatpak, turn on **Settings → General → Open Tape at login** and allow background access if prompted. This requires the desktop's Background portal.
- Windows does not yet support call detection or calendar matching.

## Development

Tape uses [Blood 0.0.30](https://github.com/anomalyco/blood/releases/tag/v0.0.30) with small native adapters in Objective-C and C. The technical guides are in Russian.

[Build and test](docs/build.md) · [Verification results](docs/verification.md) · [Audio capture](docs/capture.md) · [Call detection](docs/auto.md) · [Speech](docs/speech.md) · [Model manager](docs/model-manager.md) · [Summaries](docs/llm.md) · [Storage](docs/library.md) · [Windows](docs/windows.md) · [Releases](docs/release.md)

Tape is distributed under the [MIT license](LICENSE). Models and libraries have [separate licenses](THIRD_PARTY.md).

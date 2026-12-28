# CineMate

A native macOS media player with a scene-aware, voice-first movie companion.

CineMate v0.2.0 puts the film first. Playback uses an embedded libmpv renderer with native SwiftUI controls, an optional conversation sidebar and a local movie library.

## Install

Download the Apple Silicon application archive from the [Releases](https://github.com/aviralsingh611/CineMate/releases) page. Install the playback and scene-analysis dependencies with Homebrew:

```sh
brew install mpv ffmpeg
```

Python 3 is also required. Unzip the archive and open **CineMate.app**. The preview is ad-hoc signed and uses Homebrew's libmpv at runtime. The source targets macOS 14 or later. The release was built and tested on Apple Silicon running macOS 26, so compatibility on older macOS versions has not been verified.

## Watching

- Open or drag a local movie into the library. CineMate generates a local thumbnail, saves viewing progress and resumes where you left off.
- Play common formats, including MKV and MP4, directly. No temporary movie conversion is required.
- Choose embedded audio and subtitle tracks, or load an external subtitle file. The transport controls disappear during playback and subtitles move above the controls when needed.
- Use Space to play or pause, Left/Right to seek ten seconds, Command-L to return to the library and the full-screen button for immersive viewing.
- Press Shift-Command-M or select the microphone to ask a question. CineMate pauses the movie, speaks complete sentences as the reply arrives, and resumes playback if enabled. You can press the microphone again to interrupt speech and ask a follow-up.
- Press Command-K to open the optional conversation sidebar. Click a timestamp to revisit that scene. The sidebar's options include spoken answers, auto-resume, an optional listening sound, wake-phrase recognition, and earlier-episode memory.

Wake-phrase recognition is opt-in and requires on-device Apple Speech Recognition for the current language. When enabled, say **Hey CineMate** during a movie. It pauses listening while the companion answers or speaks. Manual speech recognition uses on-device processing when available, otherwise the Apple speech service. Earlier-episode memory is opt-in, using filename patterns such as `Series S01E02.mkv` and prior local Q&A from substantially watched earlier episodes. Spoiler confirmations are excluded from memory.

## AI provider

Open **Companion Settings** from the gear icon or Command-comma. Choose a provider, enter the model ID and any required API key, and click **Save & use model**. API keys are stored in macOS Keychain.

| Provider | Setup |
|---|---|
| Claude Code | Sign in once using `claude auth login` in Terminal. |
| OpenAI | Enter an OpenAI API key and a Chat Completions model ID, such as `gpt-4.1`. |
| Anthropic API | Enter an Anthropic API key and a Claude model ID. |
| Google Gemini | Enter a Google AI Studio API key and a Gemini model ID. |
| Ollama | Start your local Ollama server and enter an installed model ID. The default compatible URL is `http://localhost:11434/v1`. |
| OpenAI-compatible | Enter a compatible server's API base URL, model ID and optional key. |

Vision is enabled by default. Choose a model supporting image input, or turn off vision to use a text-only model with subtitles, the filename and playback timing. Cloud models use the selected provider's billing. A local Ollama model can work offline. APIs stream their responses when supported, with a JSON response fallback for compatible endpoints. Switching providers begins a new AI conversation and preserves visible prior answers.

## How the companion works

CineMate adapts Shreyansh Jain's movie companion engine from [innajain/movie-companion](https://github.com/innajain/movie-companion), commit 82997989510870b0e79f4028e17cc722b8662906. It extracts readable subtitles, sampled movie thumbnails, and frames around the current playback position. When using cloud models, these are sent to the selected provider together with the question, timestamp and conversation history. Vision can be disabled to omit images.

The scene-understanding prompt requests spoiler avoidance and explicit confirmation before revealing spoilers. Model-generated playback markers are parsed into native play, pause and seek actions. Claude Code also supports web research. Direct API models currently rely on the supplied context and model knowledge.

## Build from source

On a Mac with command-line developer tools and Homebrew:

```sh
brew install mpv ffmpeg
./build.sh
```

The build links Homebrew's libmpv and creates `../CineMate.app`. Use `MPV_PREFIX` to specify a different installed libmpv prefix if necessary. Claude Code is only needed if that provider is selected.

Run local provider protocol tests:

```sh
python3 -B -m unittest discover -s tests -v
```

## Architecture

- `PlayerUI.swift`: library, overlaid transport controls, full-screen layout and conversation.
- `CineMate.swift`: playback orchestration, streamed sentence speech, voice interruptions, and the Python companion bridge.
- `Playback.swift` and `playback/CMPlayback.c`: libmpv client and embedded OpenGL video rendering.
- `Library.swift`: local artwork, resume positions, recent movies, and optional episode memory.
- `WakeListener.swift`: opt-in on-device wake phrase.
- `AISettings.swift`: model selection, validation and Keychain storage.
- `backend/companion.py`: original scene analysis, adapted for selectable models.
- `backend/providers.py`: streaming API adapters and JSON fallback.
- `backend/worker.py`: JSON-lines bridge.
- `resources/AppIcon.icns`: CineMate icon.

## Preview status

Native playback, 4K HEVC rendering, multi-track MKV playback, embedded subtitles, seeking, library artwork, saved-position resume and full-screen controls were checked on Apple Silicon. Provider streams and playback markers were checked against local mock services. Live cloud-provider credentials and microphone/wake-phrase interaction still require an end-to-end check with a signed-in user. The OpenGL surface can decode HDR material through libmpv, but full macOS HDR/EDR output has not been validated. Library artwork uses local video frames rather than downloaded movie posters.

API references: [OpenAI Chat Completions](https://platform.openai.com/docs/api-reference/chat/create), [Anthropic Messages](https://docs.anthropic.com/en/api/messages), [Gemini GenerateContent](https://ai.google.dev/api/generate-content), [Ollama compatibility](https://docs.ollama.com/api/openai-compatibility), [mpv manual](https://mpv.io/manual/master/).

# CineMate

A native macOS movie player with an integrated, voice-first movie companion and selectable AI models.

## Run

Open **CineMate.app** in Finder. The app is built and ad-hoc signed for Apple Silicon. On this Mac, FFmpeg and Python are already installed.

Click the AI provider button in the top bar to select an AI model. Choose a provider, enter the model ID and any required API key, and click **Save & use model**. API keys are stored in macOS Keychain. The player never includes API keys in its command-line arguments or source files.

| Provider | Setup |
|---|---|
| Claude Code | Sign in once using `claude auth login` in Terminal. Uses the original project’s default model unless changed. |
| OpenAI | Enter an OpenAI API key and a Chat Completions model ID, such as `gpt-4.1`. |
| Anthropic API | Enter an Anthropic API key and a Claude model ID. |
| Google Gemini | Enter a Google AI Studio API key and a Gemini model ID. |
| Ollama | Start your local Ollama server and enter an installed model ID. The default compatible URL is `http://localhost:11434/v1`. |
| OpenAI-compatible | Enter a compatible server's API base URL, model ID and optional key. The base URL normally ends in `/v1`. |

Vision is enabled by default. Choose an image-capable model for visual scene comprehension, or turn off vision to use a text-only model with subtitles, the filename, and playback timing. If subtitles are missing, the text-only model has limited scene context. Cloud APIs incur the selected provider's charges; Ollama can work entirely locally with a locally installed model. Switching providers starts a new AI conversation and preserves existing visible answers.

Then open a local movie in CineMate. Allow microphone and speech recognition permissions when requested. Click the microphone (or press Cmd-M), ask a question, and listen to the answer. CineMate pauses playback during a question and resumes after speech if Auto-resume is enabled. Use the conversation sidebar to read prior responses. The system prompt requests spoiler protection and explicit confirmation before revealing a spoiler.

MP4, MOV and compatible formats use AVFoundation directly. Other formats such as MKV are prepared as a temporary MP4 with FFmpeg, which can take time for larger files. The original file is never modified. The original local file is used for scene analysis. This prototype indexes subtitles for AI context but does not yet display embedded or external subtitle tracks after conversion.

## How the AI works

CineMate uses Shreyansh Jain's movie companion engine to extract readable subtitles, sampled movie thumbnails, and frames around the current playback position. It passes the resulting context, timestamp, question, and conversational history to the selected provider. For cloud providers this material is sent to the selected service. When vision is off, all frame extraction and transmission are skipped.

The model receives the original scene-understanding and spoiler prompt, and can return playback markers for play, pause, and seeking. CineMate interprets these markers and controls its native player. Its microphone and speech synthesis use Apple's system frameworks. The Claude Code integration also has web search tools; the direct API adapters currently use model knowledge and movie context without live web research.

## Rebuild

On a Mac with command-line developer tools, Python 3 and FFmpeg:

```sh
brew install ffmpeg
./build.sh
```

Claude Code is only needed if the Claude Code provider is chosen.

## Architecture

- `CineMate.swift`: SwiftUI interface, AVFoundation playback, Apple speech recognition and speech synthesis, keyboard controls, and conversation lifecycle.
- `AISettings.swift`: Provider/model selection, config validation, saved settings, and Keychain secret storage.
- `backend/companion.py`: Adapted from Shreyansh Jain's Movie Companion implementation, obtained from innajain/movie-companion at commit 82997989510870b0e79f4028e17cc722b8662906. The session factory supports alternate models while preserving the original analysis and marker behavior.
- `backend/providers.py`: OpenAI-compatible, Anthropic Messages and Gemini GenerateContent adapters.
- `backend/worker.py`: JSON-lines adapter connecting the AI engine to the native player's state and actions.
- `build.sh`: Rebuilds the standalone application bundle.

Provider request and response formats were verified using local mock endpoints. Real cloud calls require the user's own API credentials and model access. Model capabilities, context limits, and response accuracy vary by provider.

API references: [OpenAI Chat Completions](https://platform.openai.com/docs/api-reference/chat/create), [Anthropic Messages](https://docs.anthropic.com/en/api/messages), [Gemini GenerateContent](https://ai.google.dev/api/generate-content), [Ollama OpenAI compatibility](https://docs.ollama.com/api/openai-compatibility).

# Voice conversation

Speaking to the assistant and hearing it answer, in the same conversation as typing. Code: `AiNanBan/Voice/`, `AiNanBan/Messaging/VoicePanel.swift`. Tests: `VoiceTests.swift` (fakes for the hardware). Related: [messaging](messaging.md) · [permissions](permissions.md) · [security](security.md) · [development environments](development-environments.md).

## What was built, and what was checked where

| | Status |
| --- | --- |
| The conversation rules (below), permission flow, mute, interrupt, end, leaving the app, audio interruption, route loss, streaming speech, reading a message aloud | **Verified by unit tests** with fake recognizer, synthesizer, permissions and audio session (40 tests) |
| The permission prompts, the denied state and the failure display | **Seen in the Simulator** (screenshots below) |
| Real microphone capture, on-device recognition, the real voice, echo cancellation, Bluetooth and CarPlay routes, a phone call arriving, battery use | **Not run.** They need a physical iPhone. The Simulator cannot run on-device recognition |

| | |
| --- | --- |
| ![Permission refused](images/0.5.0-voice-permission-denied.png) | ![Recognition failure in the Simulator](images/0.5.0-voice-simulator-recognition-failure.png) |
| Microphone refused: the reason, Open Settings (it is the one thing that fixes it) and Use text | After both permissions were allowed, the Simulator's recognizer could not start. The message is the system's own: `kLSRErrorDomain 300: Failed to initialize recognizer` |

The second screenshot is the honest result of a Simulator run: **it shows the failure path works, not that recognition works.**

## Rules the controller keeps

`VoiceConversation` (`@MainActor`, observable) runs turns on top of the same `ChatStore` as typing.

1. **Listening only while a session is open.** `begin()` opens the microphone; `end()`, leaving the app (any scene phase but active), the conversation screen closing, signing out, a call or Siri taking the audio, and any failure close it. After an interruption it does **not** resume by itself.
2. **Partial transcripts never act.** They are shown while the owner talks. Only the recognizer's final result is sent, with origin `ownerVoiceFinal`, which the permission engine treats as the owner's words and never as an approval. Approval is a tap.
3. **The assistant's voice cannot trigger itself.** The microphone is closed while it speaks and stays closed for 400 ms afterwards. This is half-duplex: **barge-in by voice is not implemented**, because it needs echo cancellation that can only be judged on a device. Interrupting is the Stop button.
4. **Generation numbers.** Each turn, and each interrupt, mute, route change or end, bumps a counter; anything still arriving for an older turn (a transcript, a sentence, a reply event) is ignored and never spoken.
5. **Recognition stays on the device.** The recognizer sets `requiresOnDeviceRecognition`. If the assistant's language cannot be recognised on the iPhone, the session does not start and says so ("your audio is never sent to a server, so use text instead"). There is no silent fallback to Apple's servers. The system's own speech-permission text says speech data "will be sent to Apple"; that is Apple's generic wording, and the app's usage description states what it actually does.
6. **Streaming speech.** The answer is cut into sentences as it is written (`SpeechSegmenter`) and each is spoken when complete, so the assistant starts talking before it has finished. A "." at the end of the text so far waits for the next character ("3.5" is not two sentences); formatting marks are not read.
7. **Failures keep their stage and their real reason.** A denied permission, an unsupported language, an audio-session error, a recognition error (with the system's domain and code), a speech error and a failed answer are different cases and say different things. Silence ("no speech detected") is not an error and just listens again.
8. **After an action is proposed** by voice the assistant says "That is waiting for your approval on the screen." Nothing is approved by speaking.

## States and the orb

`starting` → `listening` ⇄ `hearing` (words arriving) → `thinking` → `speaking` → back to `listening`; `ended` (with the reason) and `failed` (with the failure). The orb ripples while listening, hearing or speaking, breathes while thinking and rests when muted, ended or failed; every state is also written out ("Listening", "Hearing you", "Thinking…", "Speaking", "Muted") and announced to VoiceOver when it changes, never conveyed by motion or colour alone. Mute closes the microphone and keeps the session; Stop cuts the assistant off and listens; End closes everything.

## Configuration

Language and voice come from Settings → Assistant (the same choices as the preview). A message can also be read aloud on its own from its menu; that uses playback only and never opens the microphone. Reading aloud stops when a voice session starts.

## Implementation notes worth knowing

- System callbacks run on their own queues. A closure created inside a main-actor method inherits main-actor isolation and traps when the system calls it elsewhere. The first run in the Simulator did exactly that for the speech-permission callback, which crashed the app at the moment permission was granted; the callback is now created in a non-isolated helper, as are the audio tap and the recognition handler. Found by running it, not by the tests.
- Looking a voice up can block on the speech service, so it is done off the main thread with a three-second deadline and a visible reason.
- `SystemVoice.swift` (microphone, recognizer, voice, audio session) is deliberately thin and untested; the rules live in the controller.

## Checking it on a device

1. Install on a physical iPhone with the model ([steps](development-environments.md#running-on-a-physical-iphone)). In the chat tap the waveform; allow the microphone and speech recognition.
2. Say a request; confirm words appear while speaking, nothing is sent until you stop, and the answer is spoken. Ask for a reminder: confirm it waits for a tap.
3. Mute, unmute, Stop mid-answer, End. Lock the phone and switch apps during a session: it must end and say why.
4. Plug and unplug headphones, connect Bluetooth, and place a call to the iPhone during a session: it must end, and not reopen the microphone afterwards.
5. Choose a language the iPhone cannot recognise offline and confirm the session refuses with the on-device message.
6. Record recognition accuracy, time from end of speech to first spoken word, and battery over ten minutes. All **unmeasured** today.

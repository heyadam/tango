# Designing with voice in Tango

[Resonance](../Examples/Resonance.tango) is a standalone Mac example for product spec §§6.2, 6.4–6.5, 7.7 and 7.8. The AI patches extend the spec. The example uses Apple's on-device Transcribe, Generate Object and Speak patches. It needs no API key.

## Try it

Open the document in a current Debug build. Tap **Glass**, **Wood** or **Air** to audition a chime, a pair of knocks or a chord. Those pads work without a microphone or AI.

Tap the rings to hear the current description. Watch the center waveform as the voice plays. Press a sound pad to interrupt and audition another sound. If a transcript is still pending, the pad takes priority. Hold to speak again to make a new voice selection.

Press and hold **Hold to speak**. Allow microphone access if prompted. Wait for **Listening…**, then say “two soft wooden taps” and release. While you speak, loudness moves the rings. On release, the model chooses a sound. Its voice reads the new caption before the selected sound plays. Press the button again while it answers to interrupt and start another take. Try the same request with “loud” instead of “soft”. If a model is unavailable, the pads still work.

The Mac records only during Record. Changing the audio device interrupts the current take and discards it. Hold to speak again to retry. The standalone Microphone patch listens continuously while visible, so leave it out of a hold-to-talk design. The iPhone player can audition the files and speak the descriptions. Recording requires the Mac Viewer.

## Two paths from one recording

| From | To | What changes |
| --- | --- | --- |
| Interaction → Down | Transcribe → Record | Holding the button opens a recording. |
| Transcribe and Speak | Active voice → Audio Envelope | Follow the reply when Speaking is on and the microphone otherwise. |
| Audio Envelope → Value | Resonator → Level | The rings expand with the sound, before any words return. |
| Transcribe → Peak, Recording, Text and Done | Voice prompt | Keep the highest observed peak for this take. Send once for a nonempty transcript. |
| Voice prompt → Prompt and Send | Choose a sound (Generate Object) | The model gets words and a peak number. It chooses a tone, strength and short reply. |
| Choose a sound → Object and Done | Play selection | Wait for a complete answer, select a bundled file and set the volume. |
| Play selection | Speak → Text and Speak | Read the selected description. |
| Speak → Done or Failed | Play Sound and Impulse | The selected sound plays after the reply, even if speech was unavailable. A pad bypasses speech. |
| Interaction → Down | Pulse → Turned On → Stop on Speak and Generate Object | Pressing again cancels a reply without firing Done. |
| Active voice → Samples | Loop Over Array → Wave bars | Each of the 32 peaks sets the height of one bar. |

**To make a conversational version**, connect Transcribe's Text and Done directly to Generate Text's Prompt and Send. Connect its streaming Text to a text view. For a spoken response, connect the same Text and the generator's Done to Speak's Text and Speak. Use the generator's Done once per answer so each partial update doesn't restart playback. Choose apple-on-device on each patch to keep that version local too.

## Read the audio

Microphone, Transcribe and Speak expose the same outputs. Speak measures each voice separately as it plays, so unrelated system audio stays out of the signal.

| Output | Meaning | Try it on |
| --- | --- | --- |
| Level, Peak | RMS and highest absolute sample, mapped from −50…0 dB to 0…1 | Size and flash intensity |
| Low, Mid, High | Energy in 40–250 Hz, 250–2,000 Hz and 2,000–20,000 Hz, up to half the sample rate | Ring shape, brightness and fine detail |
| Frequency | Strongest spectral bin in Hz, zero in silence. A harmonic can dominate. | Color or rotation after mapping to a suitable range |
| Waveform | 32 signed peaks from −1 to 1 in time order, empty when stopped | Loop Over Array with a repeated bar view |

Frequency uses the most recent 1,024 samples. At 48 kHz each bin is about 47 Hz wide. This suits a visual response. A musical tuner needs a dedicated pitch estimator.

## Tune the feel

Start with Attack at 0.03 seconds and Release at 0.15. Increase Release for a longer tail. Set either time to zero for an immediate response in that direction. To animate an ordinary view, connect Value to a Transition with Start 1 and End 1.3, then connect its output to Scale.

To detect a sound, set Threshold just above the resting level. Active turns on when the smoothed value exceeds it. Hold keeps Active on through dips in level. Started and Ended each pulse once per change. This detects loudness, including noise. Use Transcribe's Done for words. A pause in sound alone doesn't mean a complete sentence is available.

Both voices use measured levels. The three pad sounds use an Impulse. The impulse approximates the decay of a note. It does not analyze the file. The three WAVs are original synthesized sounds. The model selects among them and suggests a volume from a fixed list. No model generates audio samples here.

## Next engine work, in order

1. **Preview a take repeatedly.** Let a designer record once and replay the same metering data while tuning a spring or shader. Store time-stamped readings in memory per Viewer. Keep them out of documents and agent logs. Replaying the readings should open no microphone and send no AI requests. Check the same take at 60 and 120 Hz.
2. **Measure clip playback.** Extend the same analysis to imported files with per-source identity and an explicit playhead. Check seeking and looping against known bursts separated by silence.
3. **Add live words.** Expose tentative text separately from final Text. Use tentative text for captions and a final pulse for downstream requests. Preserve the current press-to-interrupt behavior.

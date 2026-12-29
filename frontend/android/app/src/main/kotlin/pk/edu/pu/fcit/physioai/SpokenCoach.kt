package pk.edu.pu.fcit.physioai

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Locale
import java.util.concurrent.Executors
import kotlin.math.PI
import kotlin.math.asin
import kotlin.math.min
import kotlin.math.sign
import kotlin.math.sin

/**
 * The spoken coach on Android: what web/voice_bridge.js is in the browser,
 * with the same tones and the same rules about which line may cut off which.
 * The phone's own speech is used: nothing is recorded or sent anywhere.
 *
 * The Dart side is lib/core/voice/voice_coach_android.dart.
 */
class SpokenCoach(context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    private class Line(val text: String, val priority: Int)

    private class Note(val frequency: Double, val start: Double, val length: Double)

    private class Tone(val notes: List<Note>, val loudness: Double, val shape: Shape) {
        val seconds get() = notes.maxOf { it.start + it.length }
    }

    private enum class Shape { SINE, SQUARE, TRIANGLE }

    private companion object {
        const val TAG = "PhysioAI voice"
        const val RATE = 22050

        val TONES = mapOf(
            // Two short beeps: something to correct, carry on.
            "amber" to Tone(
                listOf(Note(740.0, 0.0, 0.14), Note(740.0, 0.23, 0.14)), 0.35, Shape.SINE,
            ),
            // An alarm: stop.
            "red" to Tone(
                listOf(
                    Note(880.0, 0.0, 0.2), Note(620.0, 0.22, 0.2),
                    Note(880.0, 0.44, 0.2), Note(620.0, 0.66, 0.2),
                ),
                0.5, Shape.SQUARE,
            ),
            // A rising chime: a set or the session is complete.
            "done" to Tone(
                listOf(Note(523.0, 0.0, 0.16), Note(784.0, 0.17, 0.26)), 0.3, Shape.SINE,
            ),
            // One short tick: a repetition has been counted (SCRUM-207).
            "rep" to Tone(listOf(Note(1046.0, 0.0, 0.06)), 0.25, Shape.TRIANGLE),
        )
    }

    private val channel = MethodChannel(messenger, "physioai/voice")
    private val main = Handler(Looper.getMainLooper())
    private val player = Executors.newSingleThreadExecutor()
    private val tracks = mutableMapOf<String, AudioTrack>()
    private val sound = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
        .build()

    private var speech: TextToSpeech? = null
    private var ready = false

    // What is being said now and what waits behind it. Only one line ever
    // waits: a coach that falls behind the movement is worse than one that
    // skips a line.
    private var current: Line? = null
    private var currentId = 0
    private var waiting: Line? = null
    private var afterTone: Runnable? = null

    init {
        channel.setMethodCallHandler(this)
        speech = TextToSpeech(context) { status -> main.post { prepared(status) } }
    }

    private fun prepared(status: Int) {
        val engine = speech ?: return
        if (status != TextToSpeech.SUCCESS) {
            // The tones still work without a speech engine.
            Log.w(TAG, "this phone has no speech engine ready")
            waiting = null
            return
        }
        for (language in listOf(Locale.UK, Locale.US, Locale.ENGLISH)) {
            if (engine.setLanguage(language) >= TextToSpeech.LANG_AVAILABLE) break
        }
        engine.setAudioAttributes(sound)
        engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(id: String?) = Unit
            override fun onDone(id: String?) = over(id)
            override fun onStop(id: String?, interrupted: Boolean) = over(id)

            @Deprecated("Deprecated in Java")
            override fun onError(id: String?) = over(id)
            override fun onError(id: String?, errorCode: Int) = over(id)
        })
        ready = true
        // Said while the engine was still getting ready.
        sayWaiting()
    }

    /** Called on the speech engine's own thread. */
    private fun over(id: String?) {
        main.post {
            // A line that was cut off reports its end late; by then another
            // may already be speaking, and that one is left alone.
            if (current == null || id != currentId.toString()) return@post
            current = null
            sayWaiting()
        }
    }

    private fun sayWaiting() {
        val next = waiting ?: return
        waiting = null
        speak(next)
    }

    private fun speak(line: Line) {
        val engine = speech
        if (engine == null || !ready) {
            waiting = line
            return
        }
        current = line
        currentId += 1
        val outcome =
            engine.speak(line.text, TextToSpeech.QUEUE_FLUSH, null, currentId.toString())
        if (outcome != TextToSpeech.SUCCESS) current = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "say" -> {
                val text = call.argument<String>("text") ?: ""
                val priority = call.argument<Int>("priority") ?: 0
                say(Line(text, priority), call.argument<String>("tone"))
                result.success(null)
            }
            // A short tick the moment a repetition is counted. It does not
            // wait for, interrupt or delay anything being said.
            "cue" -> {
                play("rep")
                result.success(null)
            }
            "stop" -> {
                stop()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    // A line more important than the one being said cuts it off; otherwise it
    // waits its turn, replacing a less important line that was waiting.
    private fun say(line: Line, tone: String?) {
        val start = {
            val saying = current
            val next = waiting
            if (saying == null && (next == null || line.priority >= next.priority)) {
                waiting = null
                speak(line)
            } else if (saying != null && line.priority > saying.priority) {
                waiting = null
                speak(line)
            } else if (next == null || line.priority >= next.priority) {
                waiting = line
            }
        }
        val wait = if (tone == null) 0L else play(tone)
        if (wait <= 0) {
            start()
            return
        }
        val saying = current
        if (saying != null && line.priority > saying.priority) {
            // The tone is not spoken over by the line it interrupts.
            waiting = null
            current = null
            speech?.stop()
        }
        clearTone()
        afterTone = Runnable {
            afterTone = null
            start()
        }.also { main.postDelayed(it, wait) }
    }

    private fun clearTone() {
        afterTone?.let(main::removeCallbacks)
        afterTone = null
    }

    /** Stops talking at once and forgets anything waiting. */
    private fun stop() {
        clearTone()
        waiting = null
        current = null
        speech?.stop()
    }

    /** Plays a tone and returns how long it lasts, in milliseconds. */
    private fun play(name: String): Long {
        val tone = TONES[name] ?: return 0
        player.execute {
            try {
                val track = tracks.getOrPut(name) { trackFor(tone) }
                if (track.playState != AudioTrack.PLAYSTATE_STOPPED) track.stop()
                track.reloadStaticData()
                track.play()
            } catch (error: RuntimeException) {
                Log.w(TAG, "a tone could not be played", error)
            }
        }
        return (tone.seconds * 1000).toLong() + 80
    }

    private fun trackFor(tone: Tone): AudioTrack {
        val samples = ShortArray(((tone.seconds + 0.05) * RATE).toInt())
        for (note in tone.notes) {
            val first = (note.start * RATE).toInt()
            val count = (note.length * RATE).toInt()
            for (i in 0 until count) {
                val t = i.toDouble() / RATE
                val wave = sin(2 * PI * note.frequency * t)
                val shaped = when (tone.shape) {
                    Shape.SINE -> wave
                    Shape.SQUARE -> sign(wave)
                    Shape.TRIANGLE -> 2 / PI * asin(wave)
                }
                // Faded in and out, so it does not click.
                val fade = min(1.0, min(t / 0.015, (note.length - t) / 0.03))
                samples[first + i] =
                    (shaped * fade * tone.loudness * Short.MAX_VALUE).toInt().toShort()
            }
        }
        val track = AudioTrack.Builder()
            .setAudioAttributes(sound)
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(RATE)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build(),
            )
            .setTransferMode(AudioTrack.MODE_STATIC)
            .setBufferSizeInBytes(samples.size * 2)
            .build()
        track.write(samples, 0, samples.size)
        return track
    }

    fun dispose() {
        stop()
        channel.setMethodCallHandler(null)
        speech?.shutdown()
        speech = null
        player.execute {
            tracks.values.forEach { it.release() }
            tracks.clear()
        }
        player.shutdown()
    }
}

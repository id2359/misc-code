// wind_chimes.scd
// A five-minute generative wind-chime piece in SuperCollider,
// carrying an earlier ChucK wind-chime idea into modal synthesis:
// each tube is a small bank of inharmonic partials with exponential
// decays, struck by a short filtered noise burst. Strikes arrive in
// gusts, so the piece breathes rather than ticking.
//
// Voiced for close listening on small desktop speakers (Audioengine
// HD3): gentle stereo spread, nothing very low, comfortable levels,
// no sudden loud strikes. It has not been auditioned on the physical
// speakers; levels were checked on the rendered file.
//
// HOW TO USE
//   1. Boot the server and evaluate the whole file: it plays live.
//   2. Or evaluate ~render.value to write wind_chimes.wav (5 minutes,
//      stereo) next to this file, using the same seeded sequence.
//
// CONTROLS -- edit these, they are the piece:
//   ~root       fundamental of the lowest tube (Hz)
//   ~scale      tube tunings as ratios of ~root (just intonation
//               pentatonic here; try [1, 9/8, 4/3, 3/2, 16/9, 2] etc.)
//   ~density    mean seconds between strikes inside a gust
//               (smaller = busier); gusts themselves come and go
//   ~decay      decay time of the fundamental partial, seconds
//   ~variation  seed and spread: change ~seed for a different
//               performance of the same piece
//   ~duration   length of the piece, seconds
//   ~brightness strike hardness, 0 (felt) to 1 (metal on metal)
//   ~space      reverb mix, 0 to 1

(
~root       = 293.66;                    // D4
~scale      = [1, 9/8, 5/4, 3/2, 5/3, 2, 9/4, 5/2, 3];
~density    = 0.55;
~decay      = 6.0;
~seed       = 20261222;
~duration   = 296;                    // + 4 s tail = 5:00 total
~brightness = 0.45;
~space      = 0.35;
~level      = 0.9;                       // master level, keep < 1

// ---- one tube ----------------------------------------------------
// Partial ratios/amps/decays of a struck metal tube (after the usual
// modal model: fundamental plus stretched, faster-decaying overtones).
SynthDef(\chime, { |out = 0, freq = 440, amp = 0.2, pan = 0,
                    decay = 6, brightness = 0.45|
    var ratios = [1, 2.76, 5.40, 8.93];
    var amps   = [1, 0.55, 0.22, 0.08];
    var decays = [1, 0.55, 0.30, 0.16];
    var sig = Mix(ratios.collect { |ratio, i|
        var env = EnvGen.kr(
            Env.perc(0.002, decay * decays[i], 1, -4));
        SinOsc.ar(freq * ratio) * amps[i] * env
    });
    // the strike itself: a breath of band-passed noise
    var strike = BPF.ar(
        WhiteNoise.ar,
        (freq * (2 + (brightness * 6))).clip(400, 9000),
        0.4
    ) * EnvGen.kr(Env.perc(0.001, 0.03 + (brightness * 0.05)))
      * (0.15 + (brightness * 0.5));
    sig = (sig + strike) * amp;
    sig = sig * EnvGen.kr(Env.linen(0, decay * 1.6, 0.1), doneAction: 2);
    Out.ar(out, Pan2.ar(sig, pan));
}).add;

// ---- room ---------------------------------------------------------
SynthDef(\chimeRoom, { |in = 16, out = 0, mix = 0.35, level = 0.5|
    var sig = In.ar(in, 2);
    var wet = FreeVerb2.ar(sig[0], sig[1], 1, 0.82, 0.35);
    sig = (sig * (1 - mix)) + (wet * mix * 0.7);
    // gentle fade at the very end so decays are never chopped
    sig = sig * EnvGen.kr(Env.linen(0.05, ~duration, 4), doneAction: 2);
    Out.ar(out, Limiter.ar(sig * level, 0.89));
}).add;

// ---- the performance ----------------------------------------------
// A seeded list of strikes: [time, freq, amp, pan]. Gusts: a slow
// random walk sets how hard the wind is blowing; strike intervals
// shrink and velocities rise with the gust strength. The same list
// drives both live playback and the offline render, so the file you
// hear is the piece this source describes.
~makeStrikes = {
    var rand = Routine { loop { 1.0.rand.yield } };  // seeded below
    var strikes = List.new;
    var t = 1.5;
    var gust = 0.3;
    thisThread.randSeed = ~seed;
    while { t < (~duration - 8) } {
        var interval, idx, freq, amp, pan;
        // wind wanders; occasionally it drops almost to nothing
        gust = (gust + 0.08.rand2).clip(0.02, 1);
        if (0.004.coin) { gust = 0.03 };
        interval = ~density * (1.6 - gust) * (0.35 + 1.3.rand);
        interval = interval.max(0.07);
        t = t + interval;
        // lower tubes are struck more often, as on a real chime
        idx = (~scale.size.rand ** 1.4).floor.asInteger
              .clip(0, ~scale.size - 1);
        freq = ~root * ~scale[idx] * (1 + 0.0006.rand2);  // slight detune
        amp = (0.10 + (0.30 * gust * (0.4 + 0.6.rand)))
              * (1 - (idx / (~scale.size * 2.2)));
        pan = ((idx / (~scale.size - 1)) * 1.2 - 0.6) + 0.25.rand2;
        strikes.add([t, freq, amp, pan.clip(-0.85, 0.85)]);
        // a gust sometimes knocks two tubes together
        if ((gust * 0.35).coin) {
            var idx2 = (idx + [1, -1, 2].choose).clip(0, ~scale.size - 1);
            strikes.add([t + 0.03.rand, ~root * ~scale[idx2],
                         amp * 0.7, pan * -0.7]);
        };
    };
    strikes.asArray;
};

// ---- live playback -------------------------------------------------
~play = {
    s.waitForBoot {
        var strikes = ~makeStrikes.value;
        var room = Synth.tail(s, \chimeRoom,
            [\in, 16, \out, 0, \mix, ~space, \level, ~level]);
        strikes.do { |strike|
            SystemClock.sched(strike[0], {
                Synth.head(s, \chime, [
                    \out, 16, \freq, strike[1], \amp, strike[2],
                    \pan, strike[3], \decay, ~decay,
                    \brightness, ~brightness
                ]);
                nil;
            });
        };
        "Wind chimes playing: % strikes over % seconds."
            .format(strikes.size, ~duration).postln;
    };
};

// ---- offline render -------------------------------------------------
// Writes wind_chimes.wav beside this file: 5 minutes, stereo,
// 44.1 kHz. Uses the identical seeded strike list as ~play.
~render = { |path|
    var strikes = ~makeStrikes.value;
    var score = Score.new;
    var node = 1000;
    path = path ?? { thisProcess.nowExecutingPath.dirname
                     +/+ "wind_chimes.wav" };
    score.add([0.0, [\d_recv, SynthDef(\chime, { |out = 0, freq = 440,
        amp = 0.2, pan = 0, decay = 6, brightness = 0.45|
        var ratios = [1, 2.76, 5.40, 8.93];
        var amps   = [1, 0.55, 0.22, 0.08];
        var decays = [1, 0.55, 0.30, 0.16];
        var sig = Mix(ratios.collect { |ratio, i|
            SinOsc.ar(freq * ratio) * amps[i] *
            EnvGen.kr(Env.perc(0.002, decay * decays[i], 1, -4))
        });
        var strike = BPF.ar(WhiteNoise.ar,
            (freq * (2 + (brightness * 6))).clip(400, 9000), 0.4)
            * EnvGen.kr(Env.perc(0.001, 0.03 + (brightness * 0.05)))
            * (0.15 + (brightness * 0.5));
        sig = (sig + strike) * amp;
        sig = sig * EnvGen.kr(Env.linen(0, decay * 1.6, 0.1),
                              doneAction: 2);
        Out.ar(out, Pan2.ar(sig, pan));
    }).asBytes]]);
    score.add([0.0, [\d_recv, SynthDef(\chimeRoom,
        { |in = 16, out = 0, mix = 0.35, level = 0.5|
        var sig = In.ar(in, 2);
        var wet = FreeVerb2.ar(sig[0], sig[1], 1, 0.82, 0.35);
        sig = (sig * (1 - mix)) + (wet * mix * 0.7);
        sig = sig * EnvGen.kr(Env.linen(0.05, ~duration, 4),
                              doneAction: 2);
        Out.ar(out, Limiter.ar(sig * level, 0.89));
    }).asBytes]]);
    // room last in execution order: it reads what the chimes wrote
    score.add([0.0, [\s_new, \chimeRoom, 999, 1, 0,
                     \in, 16, \out, 0, \mix, ~space, \level, ~level]]);
    strikes.do { |strike|
        node = node + 1;
        score.add([strike[0], [\s_new, \chime, node, 0, 0,
            \out, 16, \freq, strike[1], \amp, strike[2],
            \pan, strike[3], \decay, ~decay,
            \brightness, ~brightness]]);
    };
    score.add([~duration + 4, [\c_set, 0, 0]]);
    score.recordNRT(
        outputFilePath: path,
        sampleRate: 44100,
        headerFormat: "WAV",
        sampleFormat: "int16",
        options: ServerOptions.new.numOutputBusChannels_(2)
                                   .numInputBusChannels_(0),
        duration: ~duration + 4,
        action: { "Rendered % (% strikes).".format(path, strikes.size).postln }
    );
};

// Evaluate the file to play it live. To render instead, comment the
// next line out and evaluate ~render.value.
~play.value;
)

import wave
import numpy as np
import sherpa_onnx
from pathlib import Path

MODEL_DIR = Path("assets/models/kws").resolve()
WAV_DIR = Path("assets/models/kws/test_evaluation_wavs").resolve()

spotter = sherpa_onnx.KeywordSpotter(
    tokens=str(MODEL_DIR / 'tokens.txt'),
    encoder=str(MODEL_DIR / 'encoder.int8.onnx'),
    decoder=str(MODEL_DIR / 'decoder.int8.onnx'),
    joiner=str(MODEL_DIR / 'joiner.int8.onnx'),
    keywords_file=str(MODEL_DIR / 'hey_siri_keywords.txt'),
    num_threads=2,
    max_active_paths=4,
)

pos_files = sorted(list(WAV_DIR.glob("pos_*.wav")))
neg_files = sorted(list(WAV_DIR.glob("neg_*.wav")))

print(f"Found {len(pos_files)} positive WAVs and {len(neg_files)} negative WAVs.")

def evaluate_suite(gain: float):
    pos_hits = 0
    pos_clipped = 0
    total_samples = 0
    
    for p in pos_files:
        with wave.open(str(p), 'rb') as wf:
            data = np.frombuffer(wf.readframes(wf.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0
        
        scaled = data * gain
        clipped = np.sum((scaled > 1.0) | (scaled < -1.0))
        pos_clipped += clipped
        total_samples += len(scaled)
        clamped = np.clip(scaled, -1.0, 1.0)
        
        stream = spotter.create_stream()
        detected = False
        for i in range(0, len(clamped), 1600):
            chunk = clamped[i:i+1600]
            stream.accept_waveform(16000, chunk)
            while spotter.is_ready(stream):
                spotter.decode_stream(stream)
            res = spotter.get_result(stream)
            if res:
                detected = True
                break
        if detected:
            pos_hits += 1

    neg_alarms = 0
    for p in neg_files:
        with wave.open(str(p), 'rb') as wf:
            data = np.frombuffer(wf.readframes(wf.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0
        
        clamped = np.clip(data * gain, -1.0, 1.0)
        stream = spotter.create_stream()
        detected = False
        for i in range(0, len(clamped), 1600):
            chunk = clamped[i:i+1600]
            stream.accept_waveform(16000, chunk)
            while spotter.is_ready(stream):
                spotter.decode_stream(stream)
            res = spotter.get_result(stream)
            if res:
                detected = True
                break
        if detected:
            neg_alarms += 1

    clip_pct = (pos_clipped / total_samples) * 100 if total_samples > 0 else 0
    print(f"Gain {gain:.1f}x: Detection Rate={pos_hits}/{len(pos_files)} ({pos_hits/len(pos_files)*100:.1f}%), "
          f"False Positives={neg_alarms}/{len(neg_files)} ({(neg_alarms/len(neg_files))*100:.1f}%), "
          f"Clipping={clip_pct:.2f}%")

print("\n" + "="*70)
print("BENCHMARK: GAIN SCALING WITH THRESHOLD 0.30")
print("="*70)
for g in [1.0, 2.0, 3.0, 4.0]:
    evaluate_suite(g)

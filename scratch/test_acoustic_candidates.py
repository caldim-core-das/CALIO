import wave
from pathlib import Path
import numpy as np
import sherpa_onnx

pcm_path = Path('scratch/device_live_capture.pcm')
raw_bytes = pcm_path.read_bytes()
samples = np.frombuffer(raw_bytes, dtype=np.int16).astype(np.float32) / 32768.0

MODELS_DIR = Path('assets/models/kws')
encoder = str(MODELS_DIR / 'encoder.int8.onnx')
decoder = str(MODELS_DIR / 'decoder.int8.onnx')
joiner = str(MODELS_DIR / 'joiner.int8.onnx')
tokens_path = str(MODELS_DIR / 'tokens.txt')

intervals = [
    ("Utterance #1 (348.5s)", 348.5, 350.0),
    ("Utterance #2 (350.0s)", 350.0, 352.0),
    ("Utterance #3 (352.5s)", 352.5, 354.8),
    ("Utterance #4 (354.5s)", 354.5, 356.0),
    ("Utterance #5 (365.0s)", 365.0, 366.5),
    ("Utterance #6 (367.0s)", 367.0, 368.8),
    ("Utterance #7 (400.5s)", 400.5, 402.0),
    ("Utterance #8 (403.5s)", 403.5, 404.8),
    ("Utterance #9 (404.6s)", 404.6, 406.0),
    ("Utterance #10 (406.4s)", 406.4, 410.0),
    ("Utterance #11 (456.0s)", 456.0, 457.5),
    ("Utterance #12 (458.0s)", 458.0, 459.5),
]

# Let's test combinations of what the acoustic model heard:
# 1. ▁LOOK ▁IS
# 2. ▁LOOK ▁AS
# 3. ▁LO C US
# 4. ▁LO G IS
# 5. All 4 acoustic candidates together

acoustic_configs = [
    ("▁LOOK ▁IS", "▁LOOK ▁IS :1.5 #0.0040 @LOKESH\n"),
    ("▁LOOK ▁AS", "▁LOOK ▁AS :1.5 #0.0040 @LOKESH\n"),
    ("▁LO C US", "▁LO C US :1.5 #0.0040 @LOKESH\n"),
    ("▁LO G IS", "▁LO G IS :1.5 #0.0040 @LOKESH\n"),
    ("All 4 Acoustic Paths", "▁LOOK ▁IS :1.5 #0.0040 @LOKESH\n▁LOOK ▁AS :1.5 #0.0040 @LOKESH\n▁LO C US :1.5 #0.0040 @LOKESH\n▁LO G IS :1.5 #0.0040 @LOKESH\n"),
]

temp_file = Path('scratch/test_acoustic_eval.txt')

print("=" * 80)
print("TESTING ACOUSTIC TOKEN PATHS ON REAL HUMAN UTTERANCES OF 'LOKESH':")
print("=" * 80)

for name, kw_text in acoustic_configs:
    temp_file.write_text(kw_text, encoding='utf-8')
    spotter = sherpa_onnx.KeywordSpotter(
        tokens=tokens_path, encoder=encoder, decoder=decoder, joiner=joiner,
        keywords_file=str(temp_file), num_threads=2, max_active_paths=8
    )
    
    hits = 0
    detected_list = []
    for label, t0, t1 in intervals:
        s0 = int(t0 * 16000)
        s1 = int(t1 * 16000)
        chunk = samples[s0:s1]
        tail = np.zeros(4800, dtype=np.float32)
        
        stream = spotter.create_stream()
        det = False
        for idx in range(0, len(chunk), 1600):
            c = chunk[idx : idx + 1600]
            stream.accept_waveform(16000, c)
            while spotter.is_ready(stream):
                spotter.decode_stream(stream)
            res = spotter.get_result(stream)
            if res:
                det = True
                break
        if not det:
            stream.accept_waveform(16000, tail)
            while spotter.is_ready(stream):
                spotter.decode_stream(stream)
            res = spotter.get_result(stream)
            if res:
                det = True
        if det:
            hits += 1
            detected_list.append(label)
    print(f"{name:25} -> Hits: {hits:2d}/{len(intervals)} | {detected_list}")

print("=" * 80)
if temp_file.exists():
    temp_file.unlink()

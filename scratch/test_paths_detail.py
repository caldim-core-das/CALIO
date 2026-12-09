import wave
from pathlib import Path
import numpy as np
import sherpa_onnx

MODELS_DIR = Path('assets/models/kws')
encoder = str(MODELS_DIR / 'encoder.int8.onnx')
decoder = str(MODELS_DIR / 'decoder.int8.onnx')
joiner = str(MODELS_DIR / 'joiner.int8.onnx')
tokens_path = str(MODELS_DIR / 'tokens.txt')

pcm_path = Path('scratch/device_live_capture.pcm')
raw_bytes = pcm_path.read_bytes()
samples = np.frombuffer(raw_bytes, dtype=np.int16).astype(np.float32) / 32768.0

# Human speech intervals where user said Lokesh
intervals = [
    ("Utterance #1 (348.5s)", 348.5, 350.0),
    ("Utterance #2 (350.0s)", 350.0, 352.0),
    ("Utterance #4 (354.5s)", 354.5, 356.0),
    ("Utterance #5 (365.0s)", 365.0, 366.5),
    ("Utterance #6 (367.0s)", 367.0, 368.8),
    ("Utterance #9 (404.6s)", 404.6, 406.0),
    ("Utterance #11 (456.0s)", 456.0, 457.5),
    ("Utterance #12 (458.0s)", 458.0, 459.5),
]

# Synthetic audio
with wave.open('scratch/test_lokesh_16k.wav', 'rb') as f:
    synth_samples = np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0

configurations = [
    ("Path 1 (LO KE SH)", "▁LO KE SH :1.5 #0.0040 @LOKESH\n"),
    ("Path 2 (LO CA SH)", "▁LO CA SH :1.5 #0.0040 @LOKESH\n"),
    ("Both Paths Combined", "▁LO KE SH :1.5 #0.0040 @LOKESH\n▁LO CA SH :1.5 #0.0040 @LOKESH\n"),
]

temp_file = Path('scratch/test_path_eval.txt')

print("=" * 85)
print("INDEPENDENT KEYWORD PATH EVALUATION: Path 1 vs Path 2 vs Both")
print("=" * 85)

for cfg_name, kw_text in configurations:
    print(f"\n--- Testing Configuration: {cfg_name} ---")
    print(f"Keywords File Content:\n{kw_text.strip()}")
    temp_file.write_text(kw_text, encoding='utf-8')
    
    # 1. Load test
    load_success = False
    try:
        spotter = sherpa_onnx.KeywordSpotter(
            tokens=tokens_path, encoder=encoder, decoder=decoder, joiner=joiner,
            keywords_file=str(temp_file), num_threads=2, max_active_paths=8
        )
        load_success = True
        print(f"Loading Result: SUCCESS (pointer: {spotter})")
    except Exception as e:
        print(f"Loading Result: FAILED ({e})")
        continue

    # 2. Synthetic Audio Detection
    stream = spotter.create_stream()
    stream.accept_waveform(16000, synth_samples)
    tail = np.zeros(4800, dtype=np.float32)
    stream.accept_waveform(16000, tail)
    while spotter.is_ready(stream):
        spotter.decode_stream(stream)
    synth_res = spotter.get_result(stream)
    print(f"Synthetic Audio Detection: {'DETECTED (' + synth_res + ')' if synth_res else 'MISSED (0%)'}")

    # 3. Real Human Speech Detection
    human_hits = 0
    print("Real Human Audio Detection:")
    for label, t0, t1 in intervals:
        s0 = int(t0 * 16000)
        s1 = int(t1 * 16000)
        chunk = samples[s0:s1]
        
        s = spotter.create_stream()
        s.accept_waveform(16000, chunk)
        s.accept_waveform(16000, tail)
        while spotter.is_ready(s):
            spotter.decode_stream(s)
        res = spotter.get_result(s)
        status = f"DETECTED ({res})" if res else "MISSED"
        if res: human_hits += 1
        print(f"  {label}: {status}")
    print(f"Human Audio Detection Rate: {human_hits}/{len(intervals)} ({human_hits/len(intervals)*100:.1f}%)")

print("=" * 85)
if temp_file.exists():
    temp_file.unlink()

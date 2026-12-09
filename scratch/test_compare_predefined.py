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

# User spoke "Three" at 379.9s - 382.0s
chunk_three = samples[int(378.0 * 16000) : int(383.0 * 16000)]

# User spoke "Lokesh" at 348.5s - 351.0s
chunk_lokesh = samples[int(348.0 * 16000) : int(351.0 * 16000)]

temp_three = Path('scratch/test_three_kws.txt')
temp_three.write_text(' ▁THREE :1.0 #0.0040 @THREE\n', encoding='utf-8')

spotter_three = sherpa_onnx.KeywordSpotter(
    tokens=tokens_path, encoder=encoder, decoder=decoder, joiner=joiner,
    keywords_file=str(temp_three), num_threads=2, max_active_paths=8
)

temp_lokesh = Path('scratch/test_lokesh_kws.txt')
temp_lokesh.write_text('▁LO KE SH :1.5 #0.0040 @LOKESH\n▁LO CA SH :1.5 #0.0040 @LOKESH\n', encoding='utf-8')

spotter_lokesh = sherpa_onnx.KeywordSpotter(
    tokens=tokens_path, encoder=encoder, decoder=decoder, joiner=joiner,
    keywords_file=str(temp_lokesh), num_threads=2, max_active_paths=8
)

# Test Three on user's speech
stream3 = spotter_three.create_stream()
det3 = []
for idx in range(0, len(chunk_three), 1600):
    c = chunk_three[idx : idx + 1600]
    stream3.accept_waveform(16000, c)
    while spotter_three.is_ready(stream3):
        spotter_three.decode_stream(stream3)
    res = spotter_three.get_result(stream3)
    if res:
        det3.append((idx / 16000.0, res))

# Test Lokesh on user's speech
streamL = spotter_lokesh.create_stream()
detL = []
for idx in range(0, len(chunk_lokesh), 1600):
    c = chunk_lokesh[idx : idx + 1600]
    streamL.accept_waveform(16000, c)
    while spotter_lokesh.is_ready(streamL):
        spotter_lokesh.decode_stream(streamL)
    res = spotter_lokesh.get_result(streamL)
    if res:
        detL.append((idx / 16000.0, res))

print("=" * 80)
print("COMPARISON: Predefined 'Three' vs Custom 'Lokesh' on Same User Audio Device Stream")
print("=" * 80)
print(f"Predefined 'Three' spoken by user at ~380s -> Detected: {det3}")
print(f"Custom 'Lokesh' spoken by user at ~349s   -> Detected: {detL}")
print("=" * 80)

if temp_three.exists(): temp_three.unlink()
if temp_lokesh.exists(): temp_lokesh.unlink()

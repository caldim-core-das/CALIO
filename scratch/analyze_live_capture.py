import numpy as np
from pathlib import Path
import sherpa_onnx
import wave

pcm_path = Path('scratch/device_live_capture.pcm')
raw_bytes = pcm_path.read_bytes()
total_samples = len(raw_bytes) // 2
samples = np.frombuffer(raw_bytes, dtype=np.int16).astype(np.float32) / 32768.0

duration_s = total_samples / 16000.0
print(f"Total audio duration: {duration_s:.2f} seconds ({total_samples} samples)")

MODELS_DIR = Path('assets/models/kws')
rec = sherpa_onnx.OnlineRecognizer.from_transducer(
    encoder=str(MODELS_DIR / 'encoder.int8.onnx'),
    decoder=str(MODELS_DIR / 'decoder.int8.onnx'),
    joiner=str(MODELS_DIR / 'joiner.int8.onnx'),
    tokens=str(MODELS_DIR / 'tokens.txt'),
    num_threads=2,
    sample_rate=16000,
    feature_dim=80,
    decoding_method='greedy_search',
    provider='cpu',
)

# We can run ASR across the whole audio in 1600-sample chunks, detecting endpoints and printing transcriptions
stream = rec.create_stream()
chunk_size = 1600

print("\n--- Running Sherpa-ONNX ASR over entire device live capture ---")
current_time = 0.0
speech_segments = []

for idx in range(0, len(samples), chunk_size):
    chunk = samples[idx : idx + chunk_size]
    chunk_time = idx / 16000.0
    stream.accept_waveform(16000, chunk)
    while rec.is_ready(stream):
        rec.decode_stream(stream)
        
    if rec.is_endpoint(stream):
        res = rec.get_result(stream)
        text = str(res).strip()
        toks = rec.tokens(stream)
        if text:
            print(f"[{chunk_time:.1f}s] Endpoint: '{text}' | Tokens: {toks}")
            speech_segments.append((chunk_time, text, toks))
        rec.reset(stream)

# Drain final
tail = np.zeros(8000, dtype=np.float32)
stream.accept_waveform(16000, tail)
while rec.is_ready(stream):
    rec.decode_stream(stream)
res = rec.get_result(stream)
text = str(res).strip()
if text:
    toks = rec.tokens(stream)
    print(f"[Final] Text: '{text}' | Tokens: {toks}")
    speech_segments.append((duration_s, text, toks))

print(f"\nTotal speech segments recognized: {len(speech_segments)}")

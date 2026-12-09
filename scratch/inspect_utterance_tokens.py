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

rec = sherpa_onnx.OnlineRecognizer.from_transducer(
    encoder=encoder,
    decoder=decoder,
    joiner=joiner,
    tokens=tokens_path,
    num_threads=2,
    sample_rate=16000,
    feature_dim=80,
    decoding_method='greedy_search',
    provider='cpu',
)

intervals = [
    (348.5, 350.0),
    (350.0, 352.0),
    (352.5, 354.8),
    (354.5, 356.0),
    (365.0, 366.5),
    (367.0, 368.8),
    (400.5, 402.0),
    (403.5, 404.8),
    (404.6, 406.0),
    (406.4, 410.0),
    (456.0, 457.5),
    (458.0, 459.5),
]

print("=" * 80)
print("Detailed ASR Output for 12 Real Human 'Lokesh' Utterances:")
print("=" * 80)

for idx, (t0, t1) in enumerate(intervals):
    s0 = int(t0 * 16000)
    s1 = int(t1 * 16000)
    chunk = samples[s0:s1]
    tail = np.zeros(4800, dtype=np.float32)
    
    stream = rec.create_stream()
    stream.accept_waveform(16000, chunk)
    stream.accept_waveform(16000, tail)
    while rec.is_ready(stream):
        rec.decode_stream(stream)
        
    res = rec.get_result(stream)
    toks = rec.tokens(stream)
    json_str = rec.get_result_as_json_string(stream)
    print(f"Utterance #{idx+1} ({t0:.1f}s-{t1:.1f}s):")
    print(f"  Text: {str(res)}")
    print(f"  Tokens: {toks}")
    print(f"  JSON: {json_str}\n")

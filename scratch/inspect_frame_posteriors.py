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

# Utterance #1 (348.5s - 350.0s)
chunk = samples[int(348.5 * 16000) : int(350.0 * 16000)]

with open(tokens_path, 'r', encoding='utf-8') as f:
    token_to_id = {}
    id_to_token = {}
    for line in f:
        parts = line.strip().split()
        if len(parts) >= 2:
            token_to_id[parts[0]] = int(parts[1])
            id_to_token[int(parts[1])] = parts[0]

target_tokens = ['▁LO', 'KE', 'CA', 'SH', '▁LOOK', 'LOOK', 'IS', '▁IS', 'AS', '▁AS', 'C', 'US']
target_ids = {t: token_to_id.get(t) for t in target_tokens}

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

stream = rec.create_stream()
stream.accept_waveform(16000, chunk)
tail = np.zeros(4800, dtype=np.float32)
stream.accept_waveform(16000, tail)
while rec.is_ready(stream):
    rec.decode_stream(stream)

tokens = rec.tokens(stream)
timestamps = rec.get_result_as_json_string(stream)
print(f"Utterance #1 Recognizer Result: {tokens}")
print(f"JSON: {timestamps}\n")

# Check ys_probs:
# ys_probs in the JSON are the log-probabilities of the emitted tokens:
import json
data = json.loads(timestamps)
print(f"Emitted Tokens & Log-Probabilities:")
for tok, prob in zip(data['tokens'], data['ys_probs']):
    p_linear = np.exp(prob)
    print(f"  Token: {tok:10} | log_prob: {prob:8.4f} | prob: {p_linear:8.4f}")

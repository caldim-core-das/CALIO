import wave
from pathlib import Path
import numpy as np
import sherpa_onnx

MODELS_DIR = Path('assets/models/kws')
encoder = str(MODELS_DIR / 'encoder.int8.onnx')
decoder = str(MODELS_DIR / 'decoder.int8.onnx')
joiner = str(MODELS_DIR / 'joiner.int8.onnx')
tokens_path = str(MODELS_DIR / 'tokens.txt')

recognizer = sherpa_onnx.OnlineRecognizer.from_transducer(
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

with open(tokens_path, 'r', encoding='utf-8') as f:
    id_to_token = {}
    for line in f:
        parts = line.strip().split()
        if len(parts) >= 2:
            id_to_token[int(parts[1])] = parts[0]

words = ['lokesh', 'taylor', 'falcon']

for w in words:
    wav_path = Path(f'scratch/test_wavs/{w}.wav')
    with wave.open(str(wav_path), 'rb') as f:
        samples = np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0

    stream = recognizer.create_stream()
    for idx in range(0, len(samples), 1600):
        chunk = samples[idx : idx + 1600]
        stream.accept_waveform(16000, chunk)
        while recognizer.is_ready(stream):
            recognizer.decode_stream(stream)
    tail = np.zeros(8000, dtype=np.float32)
    stream.accept_waveform(16000, tail)
    while recognizer.is_ready(stream):
        recognizer.decode_stream(stream)

    res = recognizer.get_result(stream)
    tokens = recognizer.get_result(stream).tokens
    print(f"Word: {w.upper()}")
    print(f"  ASR Text: {res.text}")
    print(f"  ASR Tokens: {tokens}")

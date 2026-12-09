import wave
from pathlib import Path
import numpy as np
import sherpa_onnx

MODELS_DIR = Path('assets/models/kws')
encoder = str(MODELS_DIR / 'encoder.int8.onnx')
decoder = str(MODELS_DIR / 'decoder.int8.onnx')
joiner = str(MODELS_DIR / 'joiner.int8.onnx')
tokens = str(MODELS_DIR / 'tokens.txt')

# Create OnlineRecognizer
recognizer = sherpa_onnx.OnlineRecognizer.from_transducer(
    encoder=encoder,
    decoder=decoder,
    joiner=joiner,
    tokens=tokens,
    num_threads=2,
    sample_rate=16000,
    feature_dim=80,
    decoding_method='greedy_search',
    provider='cpu',
)

words = ['Lokesh', 'Robot', 'Batman', 'Friday', 'Marvel', 'Samantha', 'Alpha', 'Delta', 'Echo', 'Shadow', 'Hunter', 'Winston', 'Taylor', 'Falcon', 'Nova', 'Phoenix', 'Cyber', 'Sonic', 'Matrix', 'Titan']

print(f"{'Word':12} | {'ASR Transcription':25}")
print("-" * 40)

for w in words:
    wav_path = Path(f'scratch/test_wavs/{w.lower()}.wav')
    if not wav_path.exists():
        continue
    with wave.open(str(wav_path), 'rb') as f:
        samples = np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0

    stream = recognizer.create_stream()
    # Feed audio
    for idx in range(0, len(samples), 1600):
        chunk = samples[idx : idx + 1600]
        stream.accept_waveform(16000, chunk)
        while recognizer.is_ready(stream):
            recognizer.decode_stream(stream)
    
    # Drain remaining
    tail = np.zeros(8000, dtype=np.float32)
    stream.accept_waveform(16000, tail)
    while recognizer.is_ready(stream):
        recognizer.decode_stream(stream)

    result = recognizer.get_result(stream)
    text = str(result).strip()
    print(f"{w:12} | {text:25}")

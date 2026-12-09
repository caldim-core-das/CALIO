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

with wave.open('scratch/test_lokesh_16k.wav', 'rb') as f:
    synth_samples = np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0

temp_file = Path('scratch/test_step_by_step.txt')

def test_stream_chunks(spotter, audio_samples):
    stream = spotter.create_stream()
    detected = []
    chunk_size = 1600 # 100ms
    for idx in range(0, len(audio_samples), chunk_size):
        chunk = audio_samples[idx : idx + chunk_size]
        stream.accept_waveform(16000, chunk)
        while spotter.is_ready(stream):
            spotter.decode_stream(stream)
        res = spotter.get_result(stream)
        if res:
            detected.append((idx / 16000.0, res))
    return detected

for name, kw_line in [
    ("LO KE SH", "▁LO KE SH :1.5 #0.0040 @LOKESH\n"),
    ("LO CA SH", "▁LO CA SH :1.5 #0.0040 @LOKESH\n"),
    ("Both", "▁LO KE SH :1.5 #0.0040 @LOKESH\n▁LO CA SH :1.5 #0.0040 @LOKESH\n")
]:
    temp_file.write_text(kw_line, encoding='utf-8')
    spotter = sherpa_onnx.KeywordSpotter(
        tokens=tokens_path, encoder=encoder, decoder=decoder, joiner=joiner,
        keywords_file=str(temp_file), num_threads=2, max_active_paths=8
    )
    # Test synthetic
    d_synth = test_stream_chunks(spotter, synth_samples)
    print(f"[{name}] Synthetic Detections: {d_synth}")
    
    # Test real human live capture (around 348s to 460s where user spoke Lokesh)
    user_audio = samples[int(345 * 16000) : int(465 * 16000)]
    d_human = test_stream_chunks(spotter, user_audio)
    print(f"[{name}] Human Detections (120s of live user speech): {d_human}\n")

if temp_file.exists():
    temp_file.unlink()

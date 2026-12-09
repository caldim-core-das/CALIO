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

# The 12 human speech intervals where user said Lokesh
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

test_configs = {
    'LO KE SH': '▁LO KE SH :1.5 #0.0040 @LOKESH\n',
    'LO CA SH': '▁LO CA SH :1.5 #0.0040 @LOKESH\n',
    'Current Dual (KE+CA)': '▁LO KE SH :1.5 #0.0040 @LOKESH\n▁LO CA SH :1.5 #0.0040 @LOKESH\n',
    'LOOK IS': '▁LOOK IS :1.5 #0.0040 @LOKESH\n',
    'LOOK AS': '▁LOOK AS :1.5 #0.0040 @LOKESH\n',
    'LOOK ▁IS': '▁LOOK ▁IS :1.5 #0.0040 @LOKESH\n',
    'LOOK ▁AS': '▁LOOK ▁AS :1.5 #0.0040 @LOKESH\n',
    'LOOK variants (IS/AS)': '▁LOOK ▁IS :1.5 #0.0040 @LOKESH\n▁LOOK ▁AS :1.5 #0.0040 @LOKESH\n▁LOOK IS :1.5 #0.0040 @LOKESH\n',
}

temp_file = Path('scratch/test_cfg.txt')

print("=" * 80)
print(f"Testing {len(intervals)} Real Human 'Lokesh' Utterances from Vivo Device:")
print("=" * 80)

summary = {}
for name, kw_text in test_configs.items():
    temp_file.write_text(kw_text, encoding='utf-8')
    spotter = sherpa_onnx.KeywordSpotter(
        tokens=tokens_path, encoder=encoder, decoder=decoder, joiner=joiner,
        keywords_file=str(temp_file), num_threads=2, max_active_paths=8
    )
    
    hits = 0
    details = []
    for idx, (t0, t1) in enumerate(intervals):
        s0 = int(t0 * 16000)
        s1 = int(t1 * 16000)
        chunk = samples[s0:s1]
        tail = np.zeros(4800, dtype=np.float32)
        
        stream = spotter.create_stream()
        stream.accept_waveform(16000, chunk)
        stream.accept_waveform(16000, tail)
        while spotter.is_ready(stream):
            spotter.decode_stream(stream)
        res = spotter.get_result(stream)
        if res:
            hits += 1
            details.append(f"#{idx+1}({res})")
    summary[name] = (hits, details)
    print(f"{name:25} -> Detected: {hits:2d}/{len(intervals)} | Hits: {details}")

print("=" * 80)
if temp_file.exists():
    temp_file.unlink()

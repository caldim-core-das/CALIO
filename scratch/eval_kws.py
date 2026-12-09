import wave
from pathlib import Path
import numpy as np
import sherpa_onnx

MODELS_DIR = Path('assets/models/kws')
encoder = str(MODELS_DIR / 'encoder.int8.onnx')
decoder = str(MODELS_DIR / 'decoder.int8.onnx')
joiner = str(MODELS_DIR / 'joiner.int8.onnx')
tokens_path = str(MODELS_DIR / 'tokens.txt')

with open(tokens_path, 'r', encoding='utf-8') as f:
    vocab_set = set(line.strip().split()[0] for line in f if line.strip())

DIGRAPHS = ['SH', 'CH', 'TH', 'PH', 'CK', 'NG', 'QU']

def tokenize_protected(word_bpe):
    tokens = []
    i = 0
    n = len(word_bpe)
    while i < n:
        matched = None
        for length in range(n - i, 0, -1):
            sub = word_bpe[i : i + length]
            rem = word_bpe[i + length :]
            
            tears_digraph = False
            for dg in DIGRAPHS:
                if len(sub) > 0 and len(rem) > 0:
                    if (sub[-1] + rem[0]) == dg:
                        tears_digraph = True
                        break
            if tears_digraph:
                continue
                
            if sub in vocab_set:
                matched = sub
                i += length
                break
                
        if matched is not None:
            tokens.append(matched)
        else:
            char = word_bpe[i]
            if char in vocab_set:
                tokens.append(char)
                i += 1
            else:
                return None
    return tokens

def bpe_tokenize(text):
    words = text.upper().strip().split()
    all_toks = []
    for w in words:
        toks = tokenize_protected('\u2581' + w)
        if toks is None:
            return None
        all_toks.extend(toks)
    return ' '.join(all_toks)

words = ['Lokesh', 'Robot', 'Batman', 'Friday', 'Marvel', 'Samantha', 'Alpha', 'Delta', 'Echo', 'Shadow', 'Hunter', 'Winston', 'Taylor', 'Falcon', 'Nova', 'Phoenix', 'Cyber', 'Sonic', 'Matrix', 'Titan']

temp_file = Path('scratch/test_kws_eval.txt')

print(f"{'Word':12} | {'Tokens':25} | {'Detected':8}")
print("-" * 50)

for w in words:
    wav_path = Path(f'scratch/test_wavs/{w.lower()}.wav')
    if not wav_path.exists():
        continue
    with wave.open(str(wav_path), 'rb') as f:
        samples = np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0

    toks = bpe_tokenize(w)
    kw_id = w.upper()
    line = f"{toks} :1.5 #0.0040 @{kw_id}\n"
    temp_file.write_text(line, encoding='utf-8')

    spotter = sherpa_onnx.KeywordSpotter(
        tokens=tokens_path,
        encoder=encoder,
        decoder=decoder,
        joiner=joiner,
        keywords_file=str(temp_file),
        num_threads=2,
        max_active_paths=8,
    )
    stream = spotter.create_stream()
    detected = False
    for idx in range(0, len(samples), 1600):
        chunk = samples[idx : idx + 1600]
        stream.accept_waveform(16000, chunk)
        while spotter.is_ready(stream):
            spotter.decode_stream(stream)
        res = spotter.get_result(stream)
        if res:
            detected = True
            break
    status = "YES" if detected else "NO"
    print(f"{w:12} | {toks:25} | {status:8}")

if temp_file.exists():
    temp_file.unlink()

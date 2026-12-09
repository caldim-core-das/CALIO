import wave
import re
from pathlib import Path
import numpy as np
import sherpa_onnx

MODELS_DIR = Path('assets/models/kws')
encoder = str(MODELS_DIR / 'encoder.int8.onnx')
decoder = str(MODELS_DIR / 'decoder.int8.onnx')
joiner = str(MODELS_DIR / 'joiner.int8.onnx')
tokens_path = str(MODELS_DIR / 'tokens.txt')

with open(tokens_path, 'r', encoding='utf-8') as f:
    token_to_id = {}
    for line in f:
        parts = line.strip().split()
        if len(parts) >= 2:
            token_to_id[parts[0]] = int(parts[1])

vocab_set = set(token_to_id.keys())
DIGRAPHS = ['SH', 'CH', 'TH', 'PH', 'CK', 'NG', 'QU']

def tokenize_prefix(phrase):
    words = phrase.upper().strip().split()
    all_toks = []
    for w in words:
        wbpe = '\u2581' + w
        i = 0
        n = len(wbpe)
        while i < n:
            matched = None
            for length in range(n - i, 0, -1):
                sub = wbpe[i : i + length]
                rem = wbpe[i + length :]
                
                tears = False
                for dg in DIGRAPHS:
                    if len(sub) > 0 and len(rem) > 0:
                        if (sub[-1] + rem[0]) == dg:
                            tears = True
                            break
                if tears:
                    continue
                if sub in vocab_set:
                    matched = sub
                    i += length
                    break
            if matched is not None:
                all_toks.append(matched)
            else:
                c = wbpe[i]
                if c in vocab_set:
                    all_toks.append(c)
                    i += 1
                else:
                    return None
    return ' '.join(all_toks)

def tokenize_suffix(phrase):
    words = phrase.upper().strip().split()
    all_toks = []
    for w in words:
        wbpe = '\u2581' + w
        toks = []
        i = len(wbpe)
        while i > 0:
            matched = None
            for length in range(i, 0, -1):
                sub = wbpe[i - length : i]
                rem_left = wbpe[: i - length]
                tears = False
                for dg in DIGRAPHS:
                    if len(rem_left) > 0 and len(sub) > 0:
                        if (rem_left[-1] + sub[0]) == dg:
                            tears = True
                            break
                if tears:
                    continue
                if sub in vocab_set:
                    matched = sub
                    i -= length
                    break
            if matched is not None:
                toks.append(matched)
            else:
                c = wbpe[i - 1]
                if c in vocab_set:
                    toks.append(c)
                    i -= 1
                else:
                    return None
        toks.reverse()
        all_toks.extend(toks)
    return ' '.join(all_toks)

def get_candidate_token_lines(phrase):
    clean = phrase.upper().strip()
    words = clean.split()
    
    # 1. Base spelling
    v1 = clean
    
    # 2. Phonetic open-syllable vowel E -> A, K before A/O -> C
    w2 = []
    for w in words:
        w_sub = re.sub(r'E(SH|CH|TH|CK|ST|[BDGKLMNPRSTVZ])$', r'A\1', w)
        w_sub = re.sub(r'K(?=[AO])', 'C', w_sub)
        w2.append(w_sub)
    v2 = ' '.join(w2)
    
    # 3. Phonetic high-front vowel I <-> Y, PH -> F
    w3 = []
    for w in words:
        w_sub = w.replace('PH', 'F')
        if w_sub.endswith('I'):
            w_sub = w_sub[:-1] + 'Y'
        elif w_sub.endswith('Y'):
            w_sub = w_sub[:-1] + 'I'
        w3.append(w_sub)
    v3 = ' '.join(w3)
    
    candidates = []
    
    # Prefix tokenization of base spelling
    t1 = tokenize_prefix(v1)
    if t1 and t1 not in candidates:
        candidates.append(t1)
        
    # Prefix tokenization of phonetic variant v2 (e.g. LOKESH -> LOCASH -> LO CA SH)
    if v2 != v1:
        t2 = tokenize_prefix(v2)
        if t2 and t2 not in candidates:
            candidates.append(t2)
            
    # Suffix tokenization of base spelling (e.g. FALCON -> F AL C ON, TAYLOR -> TA Y L OR)
    t_suf = tokenize_suffix(v1)
    if t_suf and t_suf not in candidates:
        candidates.append(t_suf)
        
    # Variant v3 if space remains
    if len(candidates) < 3 and v3 != v1 and v3 != v2:
        t3 = tokenize_prefix(v3)
        if t3 and t3 not in candidates:
            candidates.append(t3)

    return candidates[:3]

words = [
    'Lokesh', 'Robot', 'Batman', 'Friday', 'Marvel',
    'Samantha', 'Alpha', 'Delta', 'Echo', 'Shadow',
    'Hunter', 'Winston', 'Taylor', 'Falcon', 'Nova',
    'Phoenix', 'Cyber', 'Sonic', 'Matrix', 'Titan'
]

temp_file = Path('scratch/test_combined_eval.txt')

print(f"{'Word':12} | {'Detected':8} | {'Candidates'}")
print("-" * 80)

results = []
for w in words:
    wav_path = Path(f'scratch/test_wavs/{w.lower()}.wav')
    if not wav_path.exists():
        continue
    with wave.open(str(wav_path), 'rb') as f:
        samples = np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0

    cand_tokens = get_candidate_token_lines(w)
    
    kw_id = w.upper()
    lines = [f"{t} :1.5 #0.0040 @{kw_id}" for t in cand_tokens]
    temp_file.write_text('\n'.join(lines) + '\n', encoding='utf-8')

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
    print(f"{w:12} | {status:8} | {' / '.join(cand_tokens)}")
    results.append((w, cand_tokens, detected))

if temp_file.exists():
    temp_file.unlink()

passed = sum(1 for _, _, d in results if d)
print("-" * 80)
print(f"Total: {len(results)}, Detected: {passed}, Missed: {len(results) - passed}")

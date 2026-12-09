import wave
import math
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

DIGRAPHS = {'SH', 'CH', 'TH', 'PH', 'CK', 'NG', 'QU'}

def dp_tokenize_word(word):
    s = '\u2581' + word.upper()
    n = len(s)
    
    dp = [(float('inf'), -1, '')] * (n + 1)
    dp[0] = (0.0, -1, '')
    
    for i in range(n):
        if dp[i][0] == float('inf'):
            continue
        for j in range(i + 1, n + 1):
            sub = s[i:j]
            if sub in token_to_id:
                splits_digraph = False
                if j < n:
                    if (s[j-1] + s[j]) in DIGRAPHS:
                        splits_digraph = True
                if splits_digraph:
                    continue
                
                tid = token_to_id[sub]
                cost = dp[i][0] + math.log(tid + 2.0)
                
                if cost < dp[j][0]:
                    dp[j] = (cost, i, sub)
                    
    if dp[n][0] == float('inf'):
        return None
        
    tokens = []
    curr = n
    while curr > 0:
        _, prev, tok = dp[curr]
        tokens.append(tok)
        curr = prev
    tokens.reverse()
    return tokens

def tokenize_phrase(phrase):
    words = phrase.upper().strip().split()
    all_toks = []
    for w in words:
        toks = dp_tokenize_word(w)
        if toks is None:
            return None
        all_toks.extend(toks)
    return ' '.join(all_toks)

def generate_pronunciation_variants(phrase):
    clean = phrase.upper().strip()
    words = clean.split()
    
    cand1 = clean
    
    # 2. Vowel nucleus E -> A and K before A/O -> C
    w_list2 = []
    for w in words:
        w_sub = w
        w_sub = re.sub(r'E(SH|CH|TH|CK|ST|[BDGKLMNPRSTVZ])$', r'A\1', w_sub)
        w_sub = re.sub(r'K(?=[AO])', 'C', w_sub)
        w_list2.append(w_sub)
    cand2 = ' '.join(w_list2)
    
    # 3. High-front vowel I <-> Y and PH -> F
    w_list3 = []
    for w in words:
        w_sub = w.replace('PH', 'F')
        if w_sub.endswith('I'):
            w_sub = w_sub[:-1] + 'Y'
        elif w_sub.endswith('Y'):
            w_sub = w_sub[:-1] + 'I'
        w_list3.append(w_sub)
    cand3 = ' '.join(w_list3)
    
    cands = [cand1]
    if cand2 != cand1:
        cands.append(cand2)
    if cand3 != cand1 and cand3 != cand2:
        cands.append(cand3)
        
    return cands

words = [
    'Lokesh', 'Robot', 'Batman', 'Friday', 'Marvel',
    'Samantha', 'Alpha', 'Delta', 'Echo', 'Shadow',
    'Hunter', 'Winston', 'Taylor', 'Falcon', 'Nova',
    'Phoenix', 'Cyber', 'Sonic', 'Matrix', 'Titan'
]

temp_file = Path('scratch/test_full_eval.txt')

print(f"{'Word':12} | {'Tokens':40} | {'Detected':8}")
print("-" * 65)

results = []
for w in words:
    wav_path = Path(f'scratch/test_wavs/{w.lower()}.wav')
    if not wav_path.exists():
        continue
    with wave.open(str(wav_path), 'rb') as f:
        samples = np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0

    variants = generate_pronunciation_variants(w)
    token_lines = []
    for v in variants:
        t = tokenize_phrase(v)
        if t:
            token_lines.append(t)
    unique_tokens = list(dict.fromkeys(token_lines))
    
    kw_id = w.upper()
    lines = [f"{t} :1.5 #0.0040 @{kw_id}" for t in unique_tokens]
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
    toks_str = ' / '.join(unique_tokens)
    print(f"{w:12} | {toks_str[:40]:40} | {status:8}")
    results.append((w, unique_tokens, detected))

if temp_file.exists():
    temp_file.unlink()

passed = sum(1 for _, _, d in results if d)
print("-" * 65)
print(f"Total: {len(results)}, Detected: {passed}, Missed: {len(results) - passed}")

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
    token_to_id = {}
    for line in f:
        parts = line.strip().split()
        if len(parts) >= 2:
            token_to_id[parts[0]] = int(parts[1])

DIGRAPHS = ['SH', 'CH', 'TH', 'PH', 'CK', 'NG', 'QU']

def segment_with_digraphs(word):
    chars = []
    i = 0
    w = word.upper()
    while i < len(w):
        if i + 1 < len(w) and w[i:i+2] in DIGRAPHS:
            chars.append(w[i:i+2])
            i += 2
        else:
            chars.append(w[i])
            i += 1
    if chars:
        chars[0] = '\u2581' + chars[0]
    return chars

def bpe_merge_protected(word):
    pieces = segment_with_digraphs(word)
    while len(pieces) > 1:
        best_pair = None
        best_idx = -1
        min_id = float('inf')
        for i in range(len(pieces) - 1):
            cand = pieces[i] + pieces[i+1]
            if cand in token_to_id:
                tid = token_to_id[cand]
                if tid < min_id:
                    min_id = tid
                    best_pair = cand
                    best_idx = i
        if best_pair is None:
            break
        pieces = pieces[:best_idx] + [best_pair] + pieces[best_idx+2:]
    return pieces

def tokenize_phrase(phrase):
    words = phrase.upper().strip().split()
    all_toks = []
    for w in words:
        all_toks.extend(bpe_merge_protected(w))
    return ' '.join(all_toks)

def generate_pronunciation_variants(phrase):
    clean = phrase.upper().strip()
    words = clean.split()
    
    # We generate up to 3 phonetic word candidates
    # 1. Base spelling
    cand1 = clean
    
    # 2. Open-syllable / medial vowel E -> A (face vowel [eɪ]) and velar K before open vowel -> C
    # e.g., LOKESH -> LOCASH, RAMESH -> RAMASH
    w_list2 = []
    for w in words:
        # replace medial 'E' before consonant clusters/endings with 'A'
        # e.g. ESH -> ASH, ED -> AD, ET -> AT, EK -> AK
        w_sub = w
        # Rule: open medial E before final consonant(s) (e.g. ESH, ED, EN, EL, ER, ET)
        w_sub = re.sub(r'E(SH|CH|TH|CK|ST|[BDGKLMNPRSTVZ])$', r'A\1', w_sub)
        # Rule: velar K before A, O -> C
        w_sub = re.sub(r'K(?=[AO])', 'C', w_sub)
        w_list2.append(w_sub)
    cand2 = ' '.join(w_list2)
    
    # 3. High-front vowel I <-> Y and PH -> F
    w_list3 = []
    for w in words:
        w_sub = w.replace('PH', 'F')
        # if ends with I -> Y or Y -> I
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

import re
print("Testing candidate generation:")
for test in ['Lokesh', 'Hey Siri', 'Robot', 'Batman', 'Friday', 'Marvel', 'Samantha', 'Alpha', 'Delta', 'Echo', 'Shadow', 'Hunter', 'Winston', 'Taylor', 'Falcon', 'Nova', 'Phoenix', 'Cyber', 'Sonic', 'Matrix', 'Titan']:
    variants = generate_pronunciation_variants(test)
    token_lines = [tokenize_phrase(v) for v in variants]
    # Unique token lines
    unique_tokens = list(dict.fromkeys(token_lines))
    print(f"{test:12} -> {unique_tokens}")

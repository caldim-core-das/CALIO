import sys
from pathlib import Path
sys.path.insert(0, str(Path.cwd()))
from scratch.run_combined_spotter_test import get_candidate_token_lines, words

tokens_path = Path('assets/models/kws/tokens.txt')
with open(tokens_path, 'r', encoding='utf-8') as f:
    token_to_id = {}
    for line in f:
        parts = line.strip().split()
        if len(parts) >= 2:
            token_to_id[parts[0]] = int(parts[1])

all_valid = True
for w in words:
    cands = get_candidate_token_lines(w)
    for c in cands:
        toks = c.split()
        for t in toks:
            if t not in token_to_id:
                print(f'INVALID TOKEN: "{t}" in word "{w}" (candidate: "{c}")')
                all_valid = False

if all_valid:
    print('ALL TOKENS ACROSS ALL 20 WORDS ARE 100% VALID IN tokens.txt!')

from pathlib import Path

tokens_path = Path('assets/models/kws/tokens.txt')
with open(tokens_path, 'r', encoding='utf-8') as f:
    vocab_set = set(line.strip().split()[0] for line in f if line.strip())

DIGRAPHS = ['SH', 'CH', 'TH', 'PH', 'CK', 'NG', 'QU']

def tokenize_prefix(word):
    word_bpe = '\u2581' + word.upper()
    toks = []
    i = 0
    n = len(word_bpe)
    while i < n:
        matched = None
        for length in range(n - i, 0, -1):
            sub = word_bpe[i : i + length]
            rem = word_bpe[i + length :]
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
            toks.append(matched)
        else:
            c = word_bpe[i]
            if c in vocab_set:
                toks.append(c)
                i += 1
            else:
                print(f'Char not in vocab: "{c}" at index {i} in "{word_bpe}"')
                return None
    return toks

for w in ['JARVIS', 'ONLINE', 'COMPUTER', 'START', 'HELLO']:
    toks = tokenize_prefix(w)
    print(f'{w}: {toks}')

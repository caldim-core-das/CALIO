with open('assets/models/kws/tokens.txt', 'r', encoding='utf-8') as f:
    real_tokens = [l.strip().split()[0] for l in f if l.strip()]

with open('lib/features/wake_word/domain/models/wake_phrase_config.dart', 'r', encoding='utf-8') as f:
    text = f.read()

import re
m = re.search(r'_kwsVocab = \[(.*?)\];', text, re.DOTALL)
vocab_items = [t.strip().strip("'") for t in m.group(1).split(',')]

print('tokens.txt count:', len(real_tokens))
print('_kwsVocab count:', len(vocab_items))

print('tokens.txt token 5:', real_tokens[5], [hex(ord(c)) for c in real_tokens[5]])
print('_kwsVocab token 5:', vocab_items[5], [hex(ord(c)) for c in vocab_items[5]])
print('tokens.txt token 20:', real_tokens[20], [hex(ord(c)) for c in real_tokens[20]])
print('_kwsVocab token 20:', vocab_items[20], [hex(ord(c)) for c in vocab_items[20]])

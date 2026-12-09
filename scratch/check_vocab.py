with open('lib/features/wake_word/domain/models/wake_phrase_config.dart', 'r', encoding='utf-8') as f:
    lines = f.readlines()

for i, l in enumerate(lines):
    if '<blk>' in l:
        print(f"Line {i}: {l[:50]}")
        # print first few tokens in this line
        tokens = l.split(',')
        for t in tokens[:6]:
            clean = t.strip().strip("'")
            print(f"  Token: {clean!r} codes: {[hex(ord(c)) for c in clean]}")
        break

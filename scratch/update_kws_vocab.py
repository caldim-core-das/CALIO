from pathlib import Path

tokens_path = Path('assets/models/kws/tokens.txt')
with open(tokens_path, 'r', encoding='utf-8') as f:
    real_tokens = [l.strip().split()[0] for l in f if l.strip()]

dart_file = Path('lib/features/wake_word/domain/models/wake_phrase_config.dart')
with open(dart_file, 'r', encoding='utf-8') as f:
    dart_text = f.read()

import re

# Format tokens as Dart string literals
formatted_tokens = []
for t in real_tokens:
    if t == "'":
        formatted_tokens.append("\"'\"")
    elif t == '"':
        formatted_tokens.append("'\"'")
    elif t == '\\':
        formatted_tokens.append("'\\\\'")
    else:
        formatted_tokens.append(f"'{t}'")

# Chunk into lines of 10
lines = []
for i in range(0, len(formatted_tokens), 10):
    lines.append('    ' + ', '.join(formatted_tokens[i:i+10]) + ',')

new_vocab_code = "  static const List<String> _kwsVocab = [\n" + '\n'.join(lines) + "\n  ];"

pattern = r'  static const List<String> _kwsVocab = \[.*?\];'
new_dart_text = re.sub(pattern, new_vocab_code, dart_text, flags=re.DOTALL)

with open(dart_file, 'w', encoding='utf-8') as f:
    f.write(new_dart_text)

print(f"Updated _kwsVocab in {dart_file} with {len(real_tokens)} exact tokens from tokens.txt!")

import sherpa_onnx
import wave
import numpy as np

spotter = sherpa_onnx.KeywordSpotter(
    tokens='assets/models/kws/tokens.txt',
    encoder='assets/models/kws/encoder.int8.onnx',
    decoder='assets/models/kws/decoder.int8.onnx',
    joiner='assets/models/kws/joiner.int8.onnx',
    keywords_file='assets/models/kws/hey_siri_keywords.txt',
    num_threads=2,
    max_active_paths=4,
)

stream = spotter.create_stream()

with wave.open('assets/models/kws/test_evaluation_wavs/pos_00.wav', 'rb') as wf:
    sample_rate = wf.getframerate()
    audio = np.frombuffer(wf.readframes(wf.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0

chunk_size = 1600 # 100ms
print(f'Total samples: {len(audio)}, sample_rate: {sample_rate}')

for i in range(0, min(15 * chunk_size, len(audio)), chunk_size):
    chunk = audio[i:i+chunk_size]
    ready_before = spotter.is_ready(stream)
    stream.accept_waveform(sample_rate, chunk)
    ready_after = spotter.is_ready(stream)
    decodes = 0
    while spotter.is_ready(stream):
        spotter.decode_stream(stream)
        decodes += 1
    ready_end = spotter.is_ready(stream)
    res = spotter.get_result(stream)
    print(f'Frame {i//chunk_size:02d}: ready_before={ready_before}, ready_after={ready_after}, decodes={decodes}, ready_end={ready_end}, result="{res}"')

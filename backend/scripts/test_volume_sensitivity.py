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

with wave.open('assets/models/kws/test_evaluation_wavs/pos_00.wav', 'rb') as wf:
    orig = np.frombuffer(wf.readframes(wf.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0

print(f"Original RMS: {np.sqrt(np.mean(orig**2))*1000:.1f}m, Peak: {np.max(np.abs(orig)):.3f}")

for scale in [1.0, 0.75, 0.50, 0.35, 0.25, 0.15, 0.10, 0.05]:
    audio = orig * scale
    stream = spotter.create_stream()
    detected = ""
    for i in range(0, len(audio), 1600):
        chunk = audio[i:i+1600]
        stream.accept_waveform(16000, chunk)
        while spotter.is_ready(stream):
            spotter.decode_stream(stream)
        res = spotter.get_result(stream)
        if res:
            detected = res
            break
    print(f"Scale {scale:.2f} (RMS={np.sqrt(np.mean(audio**2))*1000:.1f}m, Peak={np.max(np.abs(audio)):.3f}): detected='{detected}'")

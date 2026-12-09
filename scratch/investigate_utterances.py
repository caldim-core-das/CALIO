import wave
from pathlib import Path
import numpy as np
import sherpa_onnx

pcm_path = Path('scratch/device_live_capture.pcm')
raw_bytes = pcm_path.read_bytes()
samples = np.frombuffer(raw_bytes, dtype=np.int16).astype(np.float32) / 32768.0

MODELS_DIR = Path('assets/models/kws')
encoder = str(MODELS_DIR / 'encoder.int8.onnx')
decoder = str(MODELS_DIR / 'decoder.int8.onnx')
joiner = str(MODELS_DIR / 'joiner.int8.onnx')
tokens_path = str(MODELS_DIR / 'tokens.txt')

rec = sherpa_onnx.OnlineRecognizer.from_transducer(
    encoder=encoder,
    decoder=decoder,
    joiner=joiner,
    tokens=tokens_path,
    num_threads=2,
    sample_rate=16000,
    feature_dim=80,
    decoding_method='greedy_search',
    provider='cpu',
)

# Detect speech segments using simple energy VAD
frame_len = 1600 # 100ms
num_frames = len(samples) // frame_len

rms_values = []
for i in range(num_frames):
    f = samples[i * frame_len : (i + 1) * frame_len]
    rms = np.sqrt(np.mean(f * f))
    rms_values.append(rms)

rms_values = np.array(rms_values)
noise_floor = np.percentile(rms_values, 20)
speech_thresh = max(0.015, noise_floor * 3.5)

print(f"Noise floor: {noise_floor:.5f}, Speech threshold: {speech_thresh:.5f}")

in_speech = False
start_idx = 0
segments = []

for i, rms in enumerate(rms_values):
    if not in_speech and rms > speech_thresh:
        in_speech = True
        start_idx = max(0, i - 2) # 200ms lead
    elif in_speech and rms <= speech_thresh:
        # Check if silence persists for 400ms (4 frames)
        if i + 4 < num_frames and np.all(rms_values[i : i + 4] <= speech_thresh):
            in_speech = False
            end_idx = min(num_frames, i + 3) # 300ms tail
            if (end_idx - start_idx) * 0.1 >= 0.3: # at least 300ms duration
                segments.append((start_idx * frame_len, end_idx * frame_len))

print(f"Detected {len(segments)} candidate speech segments in live capture.")

# Setup Spotters
# 1. Path 1: LO KE SH
temp1 = Path('scratch/test_path1.txt')
temp1.write_text('▁LO KE SH :1.5 #0.0040 @LOKESH\n', encoding='utf-8')
spotter1 = sherpa_onnx.KeywordSpotter(
    tokens=tokens_path, encoder=encoder, decoder=decoder, joiner=joiner,
    keywords_file=str(temp1), num_threads=2, max_active_paths=8
)

# 2. Path 2: LO CA SH
temp2 = Path('scratch/test_path2.txt')
temp2.write_text('▁LO CA SH :1.5 #0.0040 @LOKESH\n', encoding='utf-8')
spotter2 = sherpa_onnx.KeywordSpotter(
    tokens=tokens_path, encoder=encoder, decoder=decoder, joiner=joiner,
    keywords_file=str(temp2), num_threads=2, max_active_paths=8
)

# 3. Both paths
temp_both = Path('scratch/test_both.txt')
temp_both.write_text('▁LO KE SH :1.5 #0.0040 @LOKESH\n▁LO CA SH :1.5 #0.0040 @LOKESH\n', encoding='utf-8')
spotter_both = sherpa_onnx.KeywordSpotter(
    tokens=tokens_path, encoder=encoder, decoder=decoder, joiner=joiner,
    keywords_file=str(temp_both), num_threads=2, max_active_paths=8
)

print("\n" + "=" * 90)
print(f"{'Time':12} | {'Dur':5} | {'ASR Text':22} | {'ASR Tokens':30} | {'KE SH':6} | {'CA SH':6} | {'Both':6}")
print("=" * 90)

seg_count = 0
for start_s, end_s in segments:
    chunk = samples[start_s:end_s]
    dur = len(chunk) / 16000.0
    t_start = start_s / 16000.0
    
    # Run ASR
    stream_asr = rec.create_stream()
    stream_asr.accept_waveform(16000, chunk)
    tail = np.zeros(4800, dtype=np.float32)
    stream_asr.accept_waveform(16000, tail)
    while rec.is_ready(stream_asr):
        rec.decode_stream(stream_asr)
    asr_res = str(rec.get_result(stream_asr)).strip()
    asr_toks = rec.tokens(stream_asr)
    
    # Run Spotter 1
    s1 = spotter1.create_stream()
    s1.accept_waveform(16000, chunk)
    s1.accept_waveform(16000, tail)
    while spotter1.is_ready(s1):
        spotter1.decode_stream(s1)
    res1 = bool(spotter1.get_result(s1))
    
    # Run Spotter 2
    s2 = spotter2.create_stream()
    s2.accept_waveform(16000, chunk)
    s2.accept_waveform(16000, tail)
    while spotter2.is_ready(s2):
        spotter2.decode_stream(s2)
    res2 = bool(spotter2.get_result(s2))
    
    # Run Spotter Both
    sb = spotter_both.create_stream()
    sb.accept_waveform(16000, chunk)
    sb.accept_waveform(16000, tail)
    while spotter_both.is_ready(sb):
        spotter_both.decode_stream(sb)
    resb = bool(spotter_both.get_result(sb))
    
    toks_str = ' '.join(asr_toks)
    print(f"{t_start:5.1f}s-{t_start+dur:4.1f}s | {dur:4.2f}s | {asr_res[:22]:22} | {toks_str[:30]:30} | {str(res1):6} | {str(res2):6} | {str(resb):6}")
    
    # Save the utterance to wav for analysis
    seg_count += 1
    out_wav = Path(f'scratch/real_utterance_{seg_count:02d}.wav')
    with wave.open(str(out_wav), 'wb') as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(16000)
        wf.writeframes((chunk * 32767.0).astype(np.int16).tobytes())

print("=" * 90)
for p in [temp1, temp2, temp_both]:
    if p.exists(): p.unlink()

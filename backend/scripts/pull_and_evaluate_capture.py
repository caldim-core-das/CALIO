import subprocess
import os
import numpy as np
import sherpa_onnx

ADB = r"C:\Users\CDSHIT\AppData\Local\Android\sdk\platform-tools\adb.exe"

# 1. Pull pristine PCM from device
cmd = [ADB, "-s", "10BD6Q25ZB000T3", "exec-out", "run-as", "com.siribot.online_siribot", "cat", "files/live_capture.pcm"]
print("Pulling live_capture.pcm from Vivo V2225...")
proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
raw_bytes = proc.stdout

print(f"Captured {len(raw_bytes)} bytes ({len(raw_bytes)//2} samples, {len(raw_bytes)/(2*16000):.2f} seconds)")

if len(raw_bytes) < 3200:
    print("Error: Capture file too small or empty.")
    exit(1)

pcm_data = np.frombuffer(raw_bytes, dtype=np.int16)
float_base = pcm_data.astype(np.float32) / 32768.0

print(f"Raw Audio Stats: min={np.min(float_base):.4f}, max={np.max(float_base):.4f}, peak={np.max(np.abs(float_base)):.4f}, RMS={np.sqrt(np.mean(float_base**2))*1000:.2f}m")

# 2. Test software gain factors: 1.0x, 2.0x, 3.0x, 4.0x
spotter = sherpa_onnx.KeywordSpotter(
    tokens='assets/models/kws/tokens.txt',
    encoder='assets/models/kws/encoder.int8.onnx',
    decoder='assets/models/kws/decoder.int8.onnx',
    joiner='assets/models/kws/joiner.int8.onnx',
    keywords_file='assets/models/kws/hey_siri_keywords.txt',
    num_threads=2,
    max_active_paths=4,
)

print("\n" + "="*70)
print("EVALUATING GAIN FACTORS (1.0x, 2.0x, 3.0x, 4.0x) AT THRESHOLD 0.30")
print("="*70)

for gain in [1.0, 2.0, 3.0, 4.0]:
    scaled = float_base * gain
    clipped = np.sum((scaled > 1.0) | (scaled < -1.0))
    clip_pct = (clipped / len(scaled)) * 100
    clamped = np.clip(scaled, -1.0, 1.0)
    
    rms = np.sqrt(np.mean(clamped**2)) * 1000
    peak = np.max(np.abs(clamped))
    
    stream = spotter.create_stream()
    detected_chunks = []
    chunk_size = 1600
    for i in range(0, len(clamped), chunk_size):
        chunk = clamped[i:i+chunk_size]
        stream.accept_waveform(16000, chunk)
        while spotter.is_ready(stream):
            spotter.decode_stream(stream)
        res = spotter.get_result(stream)
        if res:
            detected_chunks.append((i // chunk_size, res))
            spotter.reset(stream)
            
    print(f"Gain {gain:.1f}x: RMS={rms:.1f}m, Peak={peak:.3f}, Clipped={clipped} samples ({clip_pct:.2f}%), Detections={len(detected_chunks)} -> {detected_chunks}")

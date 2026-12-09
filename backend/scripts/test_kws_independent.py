import os
import sys
import time
import wave
import psutil
import subprocess
from pathlib import Path
import sherpa_onnx

MODEL_DIR = Path("assets/models/kws/sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01").resolve()
OUTPUT_DIR = Path("assets/models/kws/test_evaluation_wavs").resolve()
OUTPUT_DIR.mkdir(parents=True, exist_ok=True)


def generate_wav(text: str, voice_name: str, rate: int, output_path: Path):
    """Generates 16kHz mono 16-bit PCM WAV using Windows SpeechSynthesizer."""
    ps_cmd = f"""
    Add-Type -AssemblyName System.Speech
    $synth = New-Object System.Speech.Synthesis.SpeechSynthesizer
    $synth.SelectVoice('{voice_name}')
    $synth.Rate = {rate}
    $format = New-Object System.Speech.AudioFormat.SpeechAudioFormatInfo(16000, [System.Speech.AudioFormat.AudioBitsPerSample]::Sixteen, [System.Speech.AudioFormat.AudioChannel]::Mono)
    $synth.SetOutputToWaveFile('{str(output_path)}', $format)
    $synth.Speak('{text}')
    $synth.Dispose()
    """
    subprocess.run(["powershell", "-NoProfile", "-Command", ps_cmd], check=True, capture_output=True)


def create_test_suite():
    print("Generating audio test suite...")
    positives = [
        ("Hey Siri", "Microsoft David Desktop", 0),
        ("Hey Siri", "Microsoft Zira Desktop", 0),
        ("Hey Siri", "Microsoft David Desktop", 2),   # Faster rate
        ("Hey Siri", "Microsoft Zira Desktop", -2),  # Slower rate
        ("Hey Siri what time is it", "Microsoft David Desktop", 0),
        ("Hey Siri please call home", "Microsoft Zira Desktop", 0),
        ("Um hello Hey Siri can you hear me", "Microsoft David Desktop", 0),
        ("Hey Siri set an alarm for seven AM", "Microsoft Zira Desktop", 1),
        ("Hey Siri play some relaxing music", "Microsoft David Desktop", -1),
        ("Okay Hey Siri what is the capital of France", "Microsoft Zira Desktop", 0),
    ]

    negatives = [
        ("Hey Google what time is it", "Microsoft David Desktop", 0),
        ("Hey Google turn off the bedroom lights", "Microsoft Zira Desktop", 0),
        ("Serious discussions are important today", "Microsoft David Desktop", 0),
        ("Syria is a country located in Western Asia", "Microsoft Zira Desktop", 0),
        ("Hey buddy can you help me with this problem", "Microsoft David Desktop", 0),
        ("Hello SiriBot are you listening right now", "Microsoft Zira Desktop", 0),
        ("Series of events occurred yesterday in the city", "Microsoft David Desktop", 0),
        ("The cereal in the bowl was very crunchy", "Microsoft Zira Desktop", 0),
        ("Say something to the computer microphone", "Microsoft David Desktop", 0),
        ("Testing one two three microphone check", "Microsoft Zira Desktop", 0),
    ]

    pos_files = []
    for i, (text, voice, rate) in enumerate(positives):
        p = OUTPUT_DIR / f"pos_{i:02d}.wav"
        if not p.exists():
            generate_wav(text, voice, rate, p)
        pos_files.append((str(p), text))

    neg_files = []
    for i, (text, voice, rate) in enumerate(negatives):
        p = OUTPUT_DIR / f"neg_{i:02d}.wav"
        if not p.exists():
            generate_wav(text, voice, rate, p)
        neg_files.append((str(p), text))

    # Add real human audio files from GigaSpeech dataset included in model
    giga_0 = MODEL_DIR / "test_wavs" / "0.wav"
    giga_1 = MODEL_DIR / "test_wavs" / "1.wav"
    if giga_0.exists():
        neg_files.append((str(giga_0), "GigaSpeech human speech 0.wav (~8s)"))
    if giga_1.exists():
        neg_files.append((str(giga_1), "GigaSpeech human speech 1.wav (~15s)"))

    return pos_files, neg_files


def read_wav(filename: str):
    with wave.open(filename, "rb") as f:
        assert f.getnchannels() == 1, f"Expected 1 channel, got {f.getnchannels()}"
        assert f.getsampwidth() == 2, f"Expected 16-bit (2 bytes), got {f.getsampwidth()}"
        sample_rate = f.getframerate()
        num_frames = f.getnframes()
        data = f.readframes(num_frames)
        # Convert to float32 in [-1, 1]
        import numpy as np
        samples = np.frombuffer(data, dtype=np.int16).astype(np.float32) / 32768.0
        return samples, sample_rate


def evaluate_spotter(keywords_file: str, use_int8: bool = True):
    print("\n" + "=" * 70)
    print(f"EVALUATING SHERPA-ONNX KWS (int8={use_int8})")
    print(f"Keywords configuration: {keywords_file}")
    with open(keywords_file, "r", encoding="utf-8") as kf:
        print(f"Content: {kf.read().strip()}")
    print("=" * 70)

    encoder_suffix = ".int8.onnx" if use_int8 else ".onnx"
    decoder_suffix = ".int8.onnx" if use_int8 else ".onnx"
    joiner_suffix = ".int8.onnx" if use_int8 else ".onnx"

    encoder_path = str(MODEL_DIR / f"encoder-epoch-12-avg-2-chunk-16-left-64{encoder_suffix}")
    decoder_path = str(MODEL_DIR / f"decoder-epoch-12-avg-2-chunk-16-left-64{decoder_suffix}")
    joiner_path = str(MODEL_DIR / f"joiner-epoch-12-avg-2-chunk-16-left-64{joiner_suffix}")
    tokens_path = str(MODEL_DIR / "tokens.txt")

    process = psutil.Process(os.getpid())
    mem_before = process.memory_info().rss / (1024 * 1024)

    spotter = sherpa_onnx.KeywordSpotter(
        tokens=tokens_path,
        encoder=encoder_path,
        decoder=decoder_path,
        joiner=joiner_path,
        keywords_file=keywords_file,
        num_threads=2,
        max_active_paths=4,
    )

    mem_after = process.memory_info().rss / (1024 * 1024)
    mem_model = mem_after - mem_before
    print(f"Model Memory Footprint: {mem_model:.2f} MB (Total Process RAM: {mem_after:.2f} MB)")

    pos_files, neg_files = create_test_suite()

    # 1. Test Positives
    print("\n--- Testing Positive Audio Samples (Expect 'Hey Siri' detected) ---")
    pos_detected = 0
    pos_times = []
    total_audio_duration = 0.0
    total_processing_time = 0.0

    for path, text in pos_files:
        samples, sample_rate = read_wav(path)
        audio_dur = len(samples) / sample_rate
        total_audio_duration += audio_dur

        stream = spotter.create_stream()

        # Stream in 100ms chunks (1600 samples) to simulate live mic
        chunk_size = 1600
        detected_keyword = ""
        t0 = time.perf_counter()

        for idx in range(0, len(samples), chunk_size):
            chunk = samples[idx: idx + chunk_size]
            stream.accept_waveform(sample_rate, chunk)
            while spotter.is_ready(stream):
                spotter.decode_stream(stream)
            res = spotter.get_result(stream)
            if res:
                detected_keyword = res
                break

        elapsed = time.perf_counter() - t0
        total_processing_time += elapsed
        pos_times.append(elapsed)

        is_hit = bool(detected_keyword)
        if is_hit:
            pos_detected += 1
        status_str = "PASS (Detected)" if is_hit else "FAIL (Missed)"
        print(f"[{status_str}] text='{text}' | audio={audio_dur:.2f}s, proc={elapsed*1000:.1f}ms, res='{detected_keyword}'")

    # 2. Test Negatives
    print("\n--- Testing Negative Audio Samples (Expect NO detection) ---")
    neg_false_alarms = 0
    neg_passed = 0

    for path, text in neg_files:
        samples, sample_rate = read_wav(path)
        audio_dur = len(samples) / sample_rate
        total_audio_duration += audio_dur

        stream = spotter.create_stream()
        chunk_size = 1600
        detected_keyword = ""
        t0 = time.perf_counter()

        for idx in range(0, len(samples), chunk_size):
            chunk = samples[idx: idx + chunk_size]
            stream.accept_waveform(sample_rate, chunk)
            while spotter.is_ready(stream):
                spotter.decode_stream(stream)
            res = spotter.get_result(stream)
            if res:
                detected_keyword = res
                break

        elapsed = time.perf_counter() - t0
        total_processing_time += elapsed

        is_alarm = bool(detected_keyword)
        if is_alarm:
            neg_false_alarms += 1
            status_str = "FAIL (False Alarm)"
        else:
            neg_passed += 1
            status_str = "PASS (Silent)"
        print(f"[{status_str}] text='{text}' | audio={audio_dur:.2f}s, proc={elapsed*1000:.1f}ms, res='{detected_keyword}'")

    rtf = total_processing_time / total_audio_duration if total_audio_duration > 0 else 0.0

    print("\n" + "=" * 70)
    print("EVALUATION SUMMARY")
    print("=" * 70)
    print(f"Total Positive Samples : {len(pos_files)}")
    print(f"True Detections (Hits) : {pos_detected}/{len(pos_files)} ({pos_detected/len(pos_files)*100:.1f}%)")
    print(f"Missed Detections      : {len(pos_files)-pos_detected}")
    print(f"Total Negative Samples : {len(neg_files)}")
    print(f"True Rejections        : {neg_passed}/{len(neg_files)} ({neg_passed/len(neg_files)*100:.1f}%)")
    print(f"False Positives        : {neg_false_alarms}")
    print(f"Total Audio Evaluated  : {total_audio_duration:.2f} seconds")
    print(f"Total Processing Time  : {total_processing_time:.2f} seconds")
    print(f"Real-Time Factor (RTF) : {rtf:.4f} (Under 1.0 means faster than real-time; {1/rtf:.1f}x real-time speed)")
    print(f"Model Memory Footprint : {mem_model:.2f} MB RAM")
    print("=" * 70)

    return {
        "pos_hit_rate": pos_detected / len(pos_files),
        "false_alarm_rate": neg_false_alarms / len(neg_files),
        "rtf": rtf,
        "mem_mb": mem_model,
    }


if __name__ == "__main__":
    kws_path = str(Path("assets/models/kws/hey_siri_keywords.txt").resolve())
    evaluate_spotter(kws_path, use_int8=True)

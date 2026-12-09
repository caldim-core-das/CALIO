import wave
from pathlib import Path
import numpy as np
import sherpa_onnx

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

# Synthesize diverse names with SAPI to test acoustic recognizer
import subprocess

names = [
    'Ramesh', 'Suresh', 'Rajesh', 'Priya', 'Arjun',
    'Rohit', 'Deepak', 'Amit', 'Sanjay', 'Venkatesh',
    'Jarvis', 'Alexa', 'Oliver', 'Liam', 'Robot',
    'Batman', 'Friday', 'Falcon', 'Taylor', 'Matrix'
]

synth_script = Path('scratch/synth_diverse.ps1')
ps_code = """
Add-Type -AssemblyName System.Speech
$synth = New-Object System.Speech.Synthesis.SpeechSynthesizer
$synth.Rate = 0
New-Item -ItemType Directory -Force -Path 'scratch/test_diverse' | Out-Null
$names = @('Ramesh', 'Suresh', 'Rajesh', 'Priya', 'Arjun', 'Rohit', 'Deepak', 'Amit', 'Sanjay', 'Venkatesh', 'Jarvis', 'Alexa', 'Oliver', 'Liam', 'Robot', 'Batman', 'Friday', 'Falcon', 'Taylor', 'Matrix')
foreach ($n in $names) {
    $out = "scratch/test_diverse/" + $n.ToLower() + ".wav"
    $synth.SetOutputToWaveFile($out, (New-Object System.Speech.AudioFormat.SpeechAudioFormatInfo(16000, [System.Speech.AudioFormat.AudioBitsPerSample]::Sixteen, [System.Speech.AudioFormat.AudioChannel]::Mono)))
    $synth.Speak($n)
    $synth.SetOutputToNull()
}
"""
synth_script.write_text(ps_code, encoding='utf-8')
subprocess.run(['powershell', '-ExecutionPolicy', 'Bypass', '-File', str(synth_script)], check=True)

print("=" * 80)
print(f"{'Input Name':12} | {'ASR Text':22} | {'ASR Tokens'}")
print("=" * 80)

for n in names:
    wav_path = Path(f'scratch/test_diverse/{n.lower()}.wav')
    with wave.open(str(wav_path), 'rb') as f:
        samples = np.frombuffer(f.readframes(f.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0
    stream = rec.create_stream()
    stream.accept_waveform(16000, samples)
    tail = np.zeros(4800, dtype=np.float32)
    stream.accept_waveform(16000, tail)
    while rec.is_ready(stream):
        rec.decode_stream(stream)
    text = str(rec.get_result(stream)).strip()
    toks = rec.tokens(stream)
    print(f"{n:12} | {text:22} | {toks}")

print("=" * 80)

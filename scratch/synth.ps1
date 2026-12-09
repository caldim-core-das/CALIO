$words = @('Lokesh', 'Robot', 'Batman', 'Friday', 'Marvel', 'Samantha', 'Alpha', 'Delta', 'Echo', 'Shadow', 'Hunter', 'Winston', 'Taylor', 'Falcon', 'Nova', 'Phoenix', 'Cyber', 'Sonic', 'Matrix', 'Titan')
Add-Type -AssemblyName System.Speech
$synth = New-Object System.Speech.Synthesis.SpeechSynthesizer
$synth.Rate = 0

if (!(Test-Path 'scratch/test_wavs')) {
    New-Item -ItemType Directory -Force -Path 'scratch/test_wavs' | Out-Null
}

foreach ($w in $words) {
    $outPath = "scratch/test_wavs/" + $w.ToLower() + ".wav"
    $synth.SetOutputToWaveFile($outPath, (New-Object System.Speech.AudioFormat.SpeechAudioFormatInfo(16000, [System.Speech.AudioFormat.AudioBitsPerSample]::Sixteen, [System.Speech.AudioFormat.AudioChannel]::Mono)))
    $synth.Speak($w)
    $synth.SetOutputToNull()
    Write-Host "Synthesized $w -> $outPath"
}

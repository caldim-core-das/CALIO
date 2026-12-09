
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

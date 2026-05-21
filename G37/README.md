# MATLAB SAS Speaker Turn Pipeline

This folder contains a MATLAB version of the SAS-focused speaker turn pipeline.

Main entry point:

- `working.m`

Quick launcher:

- `main.m`

## What This MATLAB Program Does

- reads the two microphone inputs
- converts them into mono 16 kHz discrete-time signals
- creates one `combined.wav` using superposition
- detects speech turns using short-time energy and Hamming windowing
- groups turns using inter-microphone signal features
- identifies active speakers using Fourier / cepstral reference templates
- writes one `.wav` file per speaking turn
- writes one `.xlsx` diarization sheet
- writes `.csv`, `.json`, and plot files

## Folder Assumptions

By default the program expects:

- `Input (Microphone)` for the two microphone files
- `Input (Dataset)` for the reference speaker recordings
- `Output` for the final MATLAB outputs

## How To Run In MATLAB

1. Open MATLAB.
2. Change directory to the project root:

```matlab
cd('/PATH/TO/ROOT/')
```

3. Add the MATLAB folder to the path:

```matlab
addpath('Sas_group37')
```

4. Run the default pipeline:

```matlab
run(main.m)
```

Or

```matlab
summary = working( ...
    'Mic1', PATH\TO\MIC1, ...
    'Mic2',  PATH\TO\MIC2, ...
    'DatasetDir',  PATH\TO\Input (Dataset), ...
    'OutputDir',  PATH\TO\Output, 'MergeGap', 1.50, 'MinSegmentDuration', 1.00);
```

## How To Give Inputs Manually

If you want to explicitly choose the microphone files:

```matlab
summary = working( ...
    'Mic1', 'Input (Microphone)/a1.mp3', ...
    'Mic2', 'Input (Microphone)/a2.mp3');
```

If your folders are different:

```matlab
summary = working( ...
    'MicDir', 'My Microphones', ...
    'DatasetDir', 'My Reference Voices', ...
    'OutputDir', 'My MATLAB Output');
```

If you want to force the number of active speakers:

```matlab
summary = working('NumSpeakers', 3);
```

## Example With Completely Different File Names

```matlab
summary = working( ...
    'Mic1', 'Meeting Inputs/left_table_mic.m4a', ...
    'Mic2', 'Meeting Inputs/right_table_mic.mp3', ...
    'DatasetDir', 'Reference Voices', ...
    'OutputDir', 'Output_MATLAB_Custom');
```

## Output Files

By default the program writes to `Output`:

- `combined.wav`
- `turn_clips/`
- `speaker_clips/`
- `speaker_timeline.xlsx`
- `reports/turns.csv`
- `reports/summary.json`
- `plots/waveforms_labelled.png`
- `plots/speaker_clusters.png`

## SAS Concepts Used

- superposition of microphone signals
- discrete-time sampling and resampling
- short-time energy
- Hamming windowing
- cross-correlation delay estimation
- Fourier-domain spectral analysis
- cepstral template matching
- clustering of speaking turns

## Notes

- This implementation is written to avoid toolbox-heavy functions as much as possible.
- It uses `audioread`, `audiowrite`, `fft`, `interp1`, and `writetable` from standard MATLAB workflows.
- If `speaker_timeline.xlsx` fails on an older MATLAB installation, the program still writes `turns.csv`.
- If MATLAB cannot read a compressed input format on your system, convert that file to `.wav` and pass the `.wav` path instead.
- I could not execute MATLAB in this environment because neither MATLAB nor Octave is installed here, so this code was written carefully but not runtime-tested locally.

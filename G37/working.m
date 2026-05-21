function summary = working(varargin)
% SAS-focused speaker turn extraction pipeline in MATLAB.
%
% Example:
%   summary = working();
%   summary = working('NumSpeakers', 3, 'OutputDir', 'Output_MATLAB');

    rootDir = fileparts(fileparts(mfilename('fullpath')));

    parser = inputParser;
    parser.FunctionName = 'working';
    addParameter(parser, 'MicDir', fullfile(rootDir, 'Input (Microphone)'), @is_text_scalar);
    addParameter(parser, 'DatasetDir', fullfile(rootDir, 'Input (Dataset)'), @is_text_scalar);
    addParameter(parser, 'OutputDir', fullfile(rootDir, 'Output_MATLAB'), @is_text_scalar);
    addParameter(parser, 'Mic1', '', @is_text_scalar);
    addParameter(parser, 'Mic2', '', @is_text_scalar);
    addParameter(parser, 'NumSpeakers', [], @(x) isempty(x) || (isscalar(x) && x > 0));
    addParameter(parser, 'MinSpeakers', 2, @(x) isscalar(x) && x > 0);
    addParameter(parser, 'MaxSpeakers', 5, @(x) isscalar(x) && x > 0);
    addParameter(parser, 'SampleRate', 16000, @(x) isscalar(x) && x > 0);
    addParameter(parser, 'EnergyThresholdPct', 1.5, @(x) isscalar(x) && x > 0);
    addParameter(parser, 'MinSegmentDuration', 0.20, @(x) isscalar(x) && x > 0);
    addParameter(parser, 'MergeGap', 0.50, @(x) isscalar(x) && x >= 0);
    addParameter(parser, 'ScoreTolerance', 0.25, @(x) isscalar(x) && x >= 0);
    parse(parser, varargin{:});
    options = parser.Results;

    options.MicDir = resolve_path(options.MicDir, rootDir);
    options.DatasetDir = resolve_path(options.DatasetDir, rootDir);
    options.OutputDir = resolve_path(options.OutputDir, rootDir);
    if ~isempty(options.Mic1)
        options.Mic1 = resolve_path(options.Mic1, rootDir);
    end
    if ~isempty(options.Mic2)
        options.Mic2 = resolve_path(options.Mic2, rootDir);
    end

    outputDirs = ensure_output_dirs(options.OutputDir);
    [mic1Path, mic2Path] = resolve_microphone_inputs(options.MicDir, options.Mic1, options.Mic2);
    referencePaths = resolve_reference_inputs(options.DatasetDir);

    fprintf('========================================================================\n');
    fprintf('MATLAB SAS Speaker Turn Pipeline\n');
    fprintf('Mic 1          : %s\n', mic1Path);
    fprintf('Mic 2          : %s\n', mic2Path);
    fprintf('Dataset dir    : %s\n', options.DatasetDir);
    fprintf('Output dir     : %s\n', options.OutputDir);
    fprintf('========================================================================\n\n');

    fprintf('[1/7] Loading and resampling audio files\n');
    mic1 = load_audio_signal(mic1Path, options.SampleRate);
    mic2 = load_audio_signal(mic2Path, options.SampleRate);
    minLength = min(numel(mic1), numel(mic2));
    mic1 = mic1(1:minLength);
    mic2 = mic2(1:minLength);
    combined = normalize_signal((mic1 + mic2) ./ 2.0);
    combinedPath = fullfile(options.OutputDir, 'combined.wav');
    audiowrite(combinedPath, combined, options.SampleRate);
    fprintf('  Combined WAV : %s\n', combinedPath);
    fprintf('  Duration     : %.2fs\n', numel(combined) / options.SampleRate);

    fprintf('[2/7] Detecting speech turns with short-time energy\n');
    segments = detect_segments(combined, options.SampleRate, ...
        options.EnergyThresholdPct, options.MinSegmentDuration, options.MergeGap);
    if isempty(segments)
        error('No speech turns were detected. Lower the energy threshold and try again.');
    end
    fprintf('  Turns found  : %d\n', size(segments, 1));

    fprintf('[3/7] Computing SAS segment features\n');
    [segmentFeatures, segmentAudio] = compute_segment_features(mic1, mic2, segments, options.SampleRate);

    fprintf('[4/7] Building reference templates\n');
    [referenceModels, referenceNames] = fit_reference_models(referencePaths, options.SampleRate);

    maxCandidate = min([options.MaxSpeakers, numel(referenceNames), size(segments, 1)]);
    minCandidate = min(options.MinSpeakers, maxCandidate);
    if isempty(options.NumSpeakers)
        candidates = cell(1, maxCandidate - minCandidate + 1);
        candidateIndex = 1;
        for k = minCandidate:maxCandidate
            candidates{candidateIndex} = evaluate_speaker_count(k, segmentFeatures, segmentAudio, ...
                referenceModels, referenceNames, options.SampleRate);
            candidateIndex = candidateIndex + 1;
        end
        candidate = choose_best_candidate(candidates, options.ScoreTolerance);
        fprintf('  Auto selection   : ');
        for idx = 1:numel(candidates)
            if idx > 1
                fprintf(', ');
            end
            fprintf('%d spk -> mean score %.3f', candidates{idx}.NumClusters, candidates{idx}.MeanScore);
        end
        fprintf('\n');
        fprintf('  Selected count   : %d\n', candidate.NumClusters);
    else
        forced = max(1, min(options.NumSpeakers, maxCandidate));
        candidate = evaluate_speaker_count(forced, segmentFeatures, segmentAudio, ...
            referenceModels, referenceNames, options.SampleRate);
        fprintf('  Forced speaker count : %d\n', forced);
    end

    fprintf('[5/7] Writing turn clips and speaker clips\n');
    [turnRows, speakerRows] = write_turn_outputs(outputDirs, segments, candidate.Labels, ...
        candidate.Assignment, candidate.ScoreMatrix, referenceNames, segmentFeatures, ...
        segmentAudio, options.SampleRate);

    fprintf('[6/7] Writing spreadsheet, reports, and plots\n');
    turnsTable = struct2table(turnRows);
    csvPath = fullfile(outputDirs.Reports, 'turns.csv');
    writetable(turnsTable, csvPath);

    xlsxPath = fullfile(options.OutputDir, 'speaker_timeline.xlsx');
    xlsxWorked = true;
    try
        writetable(turnsTable, xlsxPath, 'FileType', 'spreadsheet');
    catch spreadsheetError
        xlsxWorked = false;
        warning('XLSX export failed: %s', spreadsheetError.message);
    end

    inactiveSpeakers = {};
    activeNames = {speakerRows.Speaker};
    for idx = 1:numel(referenceNames)
        if ~ismember(referenceNames{idx}, activeNames)
            inactiveSpeakers{end + 1} = referenceNames{idx}; %#ok<AGROW>
        end
    end

    summary = build_summary(mic1Path, mic2Path, referenceNames, combinedPath, ...
        turnRows, speakerRows, candidate, inactiveSpeakers, xlsxWorked);
    write_summary_json(fullfile(outputDirs.Reports, 'summary.json'), summary);
    render_waveform_plot(fullfile(outputDirs.Plots, 'waveforms_labelled.png'), ...
        mic1, mic2, segments, candidate.Labels, candidate.Assignment, options.SampleRate);
    render_cluster_plot(fullfile(outputDirs.Plots, 'speaker_clusters.png'), ...
        segmentFeatures(:, 1:2), candidate.Labels, candidate.Assignment);

    fprintf('[7/7] Completed\n');
    fprintf('  Turn clips     : %s\n', outputDirs.Turns);
    fprintf('  Speaker clips  : %s\n', outputDirs.Speakers);
    if xlsxWorked
        fprintf('  XLSX sheet     : %s\n', xlsxPath);
    else
        fprintf('  XLSX sheet     : failed, CSV still written to %s\n', csvPath);
    end
    fprintf('  CSV report     : %s\n', csvPath);
    fprintf('  Summary JSON   : %s\n', fullfile(outputDirs.Reports, 'summary.json'));
    fprintf('  Active speakers: %s\n', strjoin(activeNames, ', '));
    if ~isempty(inactiveSpeakers)
        fprintf('  Not detected   : %s\n', strjoin(inactiveSpeakers, ', '));
    end
end


function tf = is_text_scalar(value)
    tf = ischar(value) || (isstring(value) && isscalar(value));
end


function pathValue = resolve_path(pathValue, rootDir)
    pathValue = char(pathValue);
    if isempty(pathValue)
        return;
    end
    if is_absolute_path(pathValue)
        return;
    end
    pathValue = fullfile(rootDir, pathValue);
end


function tf = is_absolute_path(pathValue)
    if isempty(pathValue)
        tf = false;
        return;
    end
    tf = pathValue(1) == '/' || (~isempty(regexp(pathValue, '^[A-Za-z]:', 'once')));
end


function outputDirs = ensure_output_dirs(rootDir)
    outputDirs.Root = rootDir;
    outputDirs.Tmp = fullfile(rootDir, 'tmp_wav');
    outputDirs.Turns = fullfile(rootDir, 'turn_clips');
    outputDirs.Speakers = fullfile(rootDir, 'speaker_clips');
    outputDirs.Reports = fullfile(rootDir, 'reports');
    outputDirs.Plots = fullfile(rootDir, 'plots');
    fieldNames = fieldnames(outputDirs);
    for idx = 1:numel(fieldNames)
        pathValue = outputDirs.(fieldNames{idx});
        if ~exist(pathValue, 'dir')
            mkdir(pathValue);
        end
    end
end


function [mic1Path, mic2Path] = resolve_microphone_inputs(micDir, mic1Path, mic2Path)
    if ~isempty(mic1Path) && ~isempty(mic2Path)
        return;
    end
    files = list_audio_files(micDir);
    if numel(files) < 2
        error('Expected at least two microphone files in %s.', micDir);
    end
    scores = zeros(1, numel(files));
    for idx = 1:numel(files)
        [~, name, ~] = fileparts(files{idx});
        lowerName = lower(name);
        if contains_text(lowerName, 'mic1') || contains_text(lowerName, 'a1') || contains_text(lowerName, 'left')
            scores(idx) = 0;
        elseif contains_text(lowerName, 'mic2') || contains_text(lowerName, 'a2') || contains_text(lowerName, 'right')
            scores(idx) = 1;
        else
            scores(idx) = 2;
        end
    end
    [~, order] = sortrows([scores(:), (1:numel(files))']);
    mic1Path = files{order(1)};
    mic2Path = files{order(2)};
end


function files = resolve_reference_inputs(datasetDir)
    files = list_audio_files(datasetDir);
    if isempty(files)
        error('No reference speaker files found in %s.', datasetDir);
    end
end


function files = list_audio_files(folderPath)
    dirInfo = dir(folderPath);
    files = {};
    extensions = {'.aac', '.m4a', '.mp3', '.mp4', '.wav', '.3gp'};
    for idx = 1:numel(dirInfo)
        if dirInfo(idx).isdir
            continue;
        end
        [~, ~, ext] = fileparts(dirInfo(idx).name);
        if ismember(lower(ext), extensions)
            files{end + 1} = fullfile(folderPath, dirInfo(idx).name); %#ok<AGROW>
        end
    end
    files = sort(files);
end


function tf = contains_text(value, pattern)
    tf = ~isempty(strfind(value, pattern)); %#ok<STREMP>
end


function signal = load_audio_signal(filePath, targetFs)
    [audio, fs] = audioread(filePath);
    if size(audio, 2) > 1
        audio = mean(audio, 2);
    end
    audio = audio(:);
    if fs ~= targetFs
        audio = resample_signal(audio, fs, targetFs);
    end
    signal = normalize_signal(audio);
end


function y = resample_signal(x, fsIn, fsOut)
    if fsIn == fsOut
        y = x(:);
        return;
    end
    tIn = (0:numel(x) - 1)' ./ fsIn;
    tOut = (0:1 / fsOut:tIn(end))';
    y = interp1(tIn, x(:), tOut, 'linear', 'extrap');
end


function y = normalize_signal(x)
    x = x(:) - mean(x(:));
    peak = max(abs(x));
    if peak > 1e-9
        y = 0.95 .* (x ./ peak);
    else
        y = x;
    end
end


function segments = detect_segments(signal, fs, energyThresholdPct, minSegmentDuration, mergeGap)
    frameSize = round(0.025 * fs);
    hopSize = round(0.010 * fs);
    energy = short_time_energy(signal, frameSize, hopSize);
    
    % FIX APPLIED: Increased median filter kernel from 5 to 30
    energy = median_filter_1d(energy, 30); 
    
    if isempty(energy) || max(energy) <= 1e-12
        segments = zeros(0, 2);
        return;
    end

    threshold = (energyThresholdPct / 100.0) * max(energy);
    isSpeech = energy > threshold;

    starts = [];
    stops = [];
    inSegment = false;
    startFrame = 0;
    
    for idx = 1:numel(isSpeech)
        if isSpeech(idx) && ~inSegment
            inSegment = true;
            startFrame = idx;
        elseif ~isSpeech(idx) && inSegment
            inSegment = false;
            startS = (startFrame - 1) * hopSize / fs;
            endS = (idx - 1) * hopSize / fs;
            if (endS - startS) >= minSegmentDuration
                starts(end + 1) = startS; %#ok<AGROW>
                stops(end + 1) = endS; %#ok<AGROW>
            end
        end
    end

    if inSegment
        startS = (startFrame - 1) * hopSize / fs;
        endS = numel(isSpeech) * hopSize / fs;
        if (endS - startS) >= minSegmentDuration
            starts(end + 1) = startS; %#ok<AGROW>
            stops(end + 1) = endS; %#ok<AGROW>
        end
    end

    merged = [];
    for idx = 1:numel(starts)
        if isempty(merged)
            merged = [starts(idx), stops(idx)]; %#ok<AGROW>
        elseif (starts(idx) - merged(end, 2)) < mergeGap
            merged(end, 2) = stops(idx);
        else
            merged = [merged; starts(idx), stops(idx)]; %#ok<AGROW>
        end
    end
    segments = merged;
end


function energy = short_time_energy(signal, frameSize, hopSize)
    signal = signal(:);
    if isempty(signal)
        energy = [];
        return;
    end

    window = hamming_window(frameSize);
    if numel(signal) < frameSize
        padded = [signal; zeros(frameSize - numel(signal), 1)];
        energy = sum((padded .* window) .^ 2);
        return;
    end

    numFrames = 1 + floor((numel(signal) - frameSize) / hopSize);
    energy = zeros(numFrames, 1);
    for idx = 1:numFrames
        startIndex = (idx - 1) * hopSize + 1;
        frame = signal(startIndex:startIndex + frameSize - 1);
        energy(idx) = sum((frame .* window) .^ 2);
    end
end


function values = median_filter_1d(values, kernelSize)
    if isempty(values) || kernelSize <= 1
        return;
    end
    pad = floor(kernelSize / 2);
    padded = [repmat(values(1), pad, 1); values(:); repmat(values(end), pad, 1)];
    output = zeros(size(values));
    for idx = 1:numel(values)
        output(idx) = median(padded(idx:idx + kernelSize - 1));
    end
    values = output;
end


function window = hamming_window(frameSize)
    if frameSize <= 1
        window = ones(frameSize, 1);
        return;
    end
    n = (0:frameSize - 1)';
    window = 0.54 - 0.46 .* cos((2 * pi .* n) ./ (frameSize - 1));
end


function [segmentFeatures, segmentAudio] = compute_segment_features(mic1, mic2, segments, fs)
    numSegments = size(segments, 1);
    segmentFeatures = zeros(numSegments, 18); % Increased from 6 to 18 to hold MFCCs
    segmentAudio = cell(numSegments, 1);
    for idx = 1:numSegments
        startIndex = max(1, floor(segments(idx, 1) * fs) + 1);
        endIndex = min(numel(mic1), floor(segments(idx, 2) * fs));
        chunk1 = mic1(startIndex:endIndex);
        chunk2 = mic2(startIndex:endIndex);
        segmentAudio{idx} = segment_weighted_mix(chunk1, chunk2);
        [delayMs, corrPeak] = estimate_delay_ms(chunk1, chunk2, fs, 2.5);
        rms1 = sqrt(mean(chunk1 .^ 2)) + 1e-9;
        rms2 = sqrt(mean(chunk2 .^ 2)) + 1e-9;
        
        % Extract voice biometric features (MFCCs) for this segment
        frameMatrix = build_frame_feature_matrix(segmentAudio{idx}, fs);
        meanMfcc = mean(frameMatrix(:, 1:12), 1);
        
        segmentFeatures(idx, :) = [
            log(rms1 / rms2), ...
            log(rms1 * rms2), ...
            delayMs, ...
            corrPeak, ...
            spectral_centroid_hz(segmentAudio{idx}, fs) / 1000.0, ...
            segments(idx, 2) - segments(idx, 1), ...
            meanMfcc ... % Inject voice data to force accurate K-Means clustering
        ];
    end
end


function y = segment_weighted_mix(chunk1, chunk2)
    rms1 = sqrt(mean(chunk1 .^ 2)) + 1e-9;
    rms2 = sqrt(mean(chunk2 .^ 2)) + 1e-9;
    total = rms1 + rms2;
    y = normalize_signal((rms1 / total) .* chunk1 + (rms2 / total) .* chunk2);
end


function [delayMs, peak] = estimate_delay_ms(chunk1, chunk2, fs, maxDelayMs)
    if isempty(chunk1) || isempty(chunk2)
        delayMs = 0.0;
        peak = 0.0;
        return;
    end

    x = normalize_signal(chunk1);
    y = normalize_signal(chunk2);
    nFft = 1;
    while nFft < (numel(x) + numel(y))
        nFft = nFft * 2;
    end

    xSpec = fft(x, nFft);
    ySpec = fft(y, nFft);
    cross = xSpec .* conj(ySpec);
    cross = cross ./ (abs(cross) + 1e-9);
    corr = real(ifft(cross, nFft));

    maxShift = max(1, round((maxDelayMs / 1000.0) * fs));
    corr = [corr(end - maxShift + 1:end); corr(1:maxShift + 1)];
    [peak, bestIndex] = max(corr);
    bestShift = bestIndex - (maxShift + 1);
    delayMs = 1000.0 * bestShift / fs;
end


function centroidHz = spectral_centroid_hz(signal, fs)
    if isempty(signal)
        centroidHz = 0.0;
        return;
    end
    nFft = max(1024, numel(signal));
    window = hamming_window(numel(signal));
    spectrum = abs(fft(signal(:) .* window, nFft)) .^ 2;
    spectrum = spectrum(1:floor(nFft / 2) + 1);
    if sum(spectrum) <= 1e-12
        centroidHz = 0.0;
        return;
    end
    freqs = ((0:numel(spectrum) - 1)' .* fs) ./ nFft;
    centroidHz = sum(freqs .* spectrum) / sum(spectrum);
end


function [referenceModels, referenceNames] = fit_reference_models(referencePaths, fs)
    referenceNames = cell(1, numel(referencePaths));
    referenceModels = cell(1, numel(referencePaths));
    for idx = 1:numel(referencePaths)
        signal = load_audio_signal(referencePaths{idx}, fs);
        featureMatrix = build_frame_feature_matrix(signal, fs);
        model.Name = strip_extension(referencePaths{idx});
        model.Mean = mean(featureMatrix, 1);
        model.Var = var(featureMatrix, 0, 1) + 1e-3;
        referenceModels{idx} = model;
        referenceNames{idx} = model.Name;
    end
end


function name = strip_extension(filePath)
    [~, name, ~] = fileparts(filePath);
end


function featureMatrix = build_frame_feature_matrix(signal, fs)
    [frames, energy] = collect_frames(signal, fs, 0.030, 0.010);
    if isempty(frames)
        featureMatrix = zeros(1, 17);
        return;
    end

    threshold = 0.08 * max(energy);
    voiced = find(energy > threshold);
    if numel(voiced) < 20
        [~, order] = sort(energy, 'descend');
        voiced = order(1:min(180, numel(order)));
    end
    selected = frames(:, voiced)';

    mfcc = compute_mfcc_matrix(selected, fs, 1024, 24, 13);
    if isempty(mfcc)
        mfcc = zeros(size(selected, 1), 12);
    end

    nFft = 1024;
    spectrum = abs(fft(selected, nFft, 2)) .^ 2 + 1e-8;
    spectrum = spectrum(:, 1:floor(nFft / 2) + 1);
    spectrumNorm = spectrum ./ max(sum(spectrum, 2), 1e-12);
    freqs = ((0:size(spectrum, 2) - 1) .* fs) ./ nFft;

    centroid = (spectrumNorm * freqs(:)) ./ 4000.0;
    rolloff = zeros(size(selected, 1), 1);
    cumsumSpectrum = cumsum(spectrumNorm, 2);
    for idx = 1:size(cumsumSpectrum, 1)
        rolloffIndex = find(cumsumSpectrum(idx, :) >= 0.85, 1, 'first');
        if isempty(rolloffIndex)
            rolloffIndex = size(cumsumSpectrum, 2);
        end
        rolloff(idx) = freqs(rolloffIndex) / 8000.0;
    end

    zcr = mean(selected(:, 1:end - 1) .* selected(:, 2:end) < 0, 2);
    flatness = exp(mean(log(spectrum), 2)) ./ mean(spectrum, 2);
    pitch = zeros(size(selected, 1), 1);
    for idx = 1:size(selected, 1)
        pitch(idx) = frame_pitch_hz(selected(idx, :), fs) / 400.0;
    end

    featureMatrix = [mfcc, centroid, rolloff, zcr, flatness, pitch];
end


function [frames, energy] = collect_frames(signal, fs, frameSeconds, hopSeconds)
    frameSize = round(frameSeconds * fs);
    hopSize = round(hopSeconds * fs);
    signal = normalize_signal(signal(:));
    if numel(signal) < frameSize
        signal = [signal; zeros(frameSize - numel(signal), 1)];
    end
    window = hamming_window(frameSize);
    numFrames = 1 + floor((numel(signal) - frameSize) / hopSize);
    frames = zeros(frameSize, numFrames);
    energy = zeros(numFrames, 1);
    for idx = 1:numFrames
        startIndex = (idx - 1) * hopSize + 1;
        frame = signal(startIndex:startIndex + frameSize - 1) .* window;
        frames(:, idx) = frame;
        energy(idx) = sum(frame .^ 2);
    end
end


function coeffs = compute_mfcc_matrix(frames, fs, nFft, nMels, nCoeffs)
    if isempty(frames)
        coeffs = zeros(0, nCoeffs - 1);
        return;
    end
    spectrum = abs(fft(frames, nFft, 2)) .^ 2;
    spectrum = spectrum(:, 1:floor(nFft / 2) + 1);
    filterBank = mel_filterbank(fs, nFft, nMels, 50.0, fs / 2.0);
    melEnergies = log(max(spectrum * filterBank', 1e-8));
    dctBasis = dct_matrix(size(filterBank, 1), nCoeffs);
    coeffs = melEnergies * dctBasis';
    coeffs = coeffs(:, 2:nCoeffs);
end


function bank = mel_filterbank(fs, nFft, nMels, fMin, fMax)
    melPoints = linspace(hz_to_mel(fMin), hz_to_mel(fMax), nMels + 2);
    hzPoints = arrayfun(@mel_to_hz, melPoints);
    bins = floor((nFft + 1) .* hzPoints ./ fs);
    bank = zeros(nMels, floor(nFft / 2) + 1);
    for melIdx = 2:(nMels + 1)
        left = bins(melIdx - 1) + 1;
        center = max(bins(melIdx) + 1, left + 1);
        right = max(bins(melIdx + 1) + 1, center + 1);
        for binIdx = left:min(center, size(bank, 2))
            bank(melIdx - 1, binIdx) = (binIdx - left) / max(center - left, 1);
        end
        for binIdx = center:min(right, size(bank, 2))
            bank(melIdx - 1, binIdx) = (right - binIdx) / max(right - center, 1);
        end
    end
end


function value = hz_to_mel(hz)
    value = 2595.0 * log10(1.0 + hz / 700.0);
end


function value = mel_to_hz(mel)
    value = 700.0 * (10 .^ (mel / 2595.0) - 1.0);
end


function basis = dct_matrix(nInputs, nOutputs)
    basis = zeros(nOutputs, nInputs);
    scale0 = sqrt(1.0 / nInputs);
    scale = sqrt(2.0 / nInputs);
    for outIdx = 0:(nOutputs - 1)
        for inIdx = 0:(nInputs - 1)
            basis(outIdx + 1, inIdx + 1) = cos(pi * outIdx * (2 * inIdx + 1) / (2 * nInputs));
        end
        if outIdx == 0
            basis(outIdx + 1, :) = basis(outIdx + 1, :) * scale0;
        else
            basis(outIdx + 1, :) = basis(outIdx + 1, :) * scale;
        end
    end
end


function pitchHz = frame_pitch_hz(frame, fs)
    frame = frame(:);
    corr = autocorr_positive_lags(frame);
    low = max(1, round(fs / 350.0));
    high = min(numel(corr), round(fs / 70.0));
    corr(1:low) = 0;
    if high <= low
        pitchHz = 0.0;
        return;
    end
    [peak, peakIndexRelative] = max(corr(low:high));
    peakIndex = low + peakIndexRelative - 1;
    if peak <= 0.18 * max(corr(1), 1e-9)
        pitchHz = 0.0;
    else
        pitchHz = fs / peakIndex;
    end
end


function corr = autocorr_positive_lags(frame)
    frame = frame(:);
    n = numel(frame);
    corr = zeros(n, 1);
    for lag = 0:(n - 1)
        corr(lag + 1) = sum(frame(1:n - lag) .* frame(1 + lag:n));
    end
end


function candidate = evaluate_speaker_count(k, segmentFeatures, segmentAudio, referenceModels, referenceNames, fs)
    [labels, centroids] = cluster_segment_features(segmentFeatures, k);
    clusterSignals = build_cluster_signals(segmentAudio, labels, k);
    scoreMatrix = zeros(k, numel(referenceModels));
    margins = zeros(k, 1);

    for clusterIdx = 1:k
        clusterScores = zeros(1, numel(referenceModels));
        for refIdx = 1:numel(referenceModels)
            clusterScores(refIdx) = average_log_likelihood(clusterSignals{clusterIdx}, referenceModels{refIdx}, fs);
        end
        scoreMatrix(clusterIdx, :) = clusterScores;
        sortedScores = sort(clusterScores, 'descend');
        if numel(sortedScores) > 1
            margins(clusterIdx) = sortedScores(1) - sortedScores(2);
        else
            margins(clusterIdx) = inf;
        end
    end

    [assignment, totalScore] = best_unique_assignment(scoreMatrix, referenceNames);
    candidate.NumClusters = k;
    candidate.Labels = labels;
    candidate.Centroids = centroids;
    candidate.ClusterSignals = clusterSignals;
    candidate.ScoreMatrix = scoreMatrix;
    candidate.Assignment = assignment;
    candidate.TotalScore = totalScore;
    candidate.MeanScore = totalScore / max(k, 1);
    candidate.MinMargin = min(margins);
    candidate.AvgMargin = mean(margins);
end


function [labels, centroids] = cluster_segment_features(features, k)
    if isempty(features)
        labels = zeros(0, 1);
        centroids = zeros(0, size(features, 2));
        return;
    end
    if k == 1
        labels = ones(size(features, 1), 1);
        centroids = mean(features, 1);
        return;
    end

    featureMean = mean(features, 1);
    featureStd = std(features, 0, 1);
    featureStd(featureStd < 1e-6) = 1.0;
    scaled = (features - featureMean) ./ featureStd;
    labels = run_kmeans(scaled, k, 12, 60);

    centroids = zeros(k, size(features, 2));
    for idx = 1:k
        mask = labels == idx;
        centroids(idx, :) = mean(features(mask, :), 1);
    end
    [~, order] = sort(centroids(:, 1), 'ascend');
    remapped = zeros(size(labels));
    orderedCentroids = zeros(size(centroids));
    for newIdx = 1:k
        oldIdx = order(newIdx);
        remapped(labels == oldIdx) = newIdx;
        orderedCentroids(newIdx, :) = centroids(oldIdx, :);
    end
    labels = remapped;
    centroids = orderedCentroids;
end


function labels = run_kmeans(features, k, numInits, maxIter)
    numPoints = size(features, 1);
    bestInertia = inf;
    labels = ones(numPoints, 1);
    rng(42);
    for initIdx = 1:numInits
        centroids = kmeans_plus_plus_init(features, k);
        currentLabels = ones(numPoints, 1);
        for iterIdx = 1:maxIter
            distances = pairwise_squared_distance(features, centroids);
            [~, currentLabels] = min(distances, [], 2);
            newCentroids = centroids;
            for clusterIdx = 1:k
                mask = currentLabels == clusterIdx;
                if any(mask)
                    newCentroids(clusterIdx, :) = mean(features(mask, :), 1);
                else
                    newCentroids(clusterIdx, :) = features(randi(numPoints), :);
                end
            end
            if max(abs(newCentroids(:) - centroids(:))) < 1e-5
                centroids = newCentroids;
                break;
            end
            centroids = newCentroids;
        end
        distances = pairwise_squared_distance(features, centroids);
        inertia = 0.0;
        for rowIdx = 1:numPoints
            inertia = inertia + distances(rowIdx, currentLabels(rowIdx));
        end
        if inertia < bestInertia
            bestInertia = inertia;
            labels = currentLabels;
        end
    end
end


function centroids = kmeans_plus_plus_init(features, k)
    numPoints = size(features, 1);
    centroids = zeros(k, size(features, 2));
    firstIndex = randi(numPoints);
    centroids(1, :) = features(firstIndex, :);
    closestDist = sum((features - centroids(1, :)) .^ 2, 2);
    for clusterIdx = 2:k
        total = sum(closestDist);
        if total <= 1e-12
            nextIndex = randi(numPoints);
        else
            probabilities = closestDist ./ total;
            nextIndex = sample_discrete(probabilities);
        end
        centroids(clusterIdx, :) = features(nextIndex, :);
        newDist = sum((features - centroids(clusterIdx, :)) .^ 2, 2);
        closestDist = min(closestDist, newDist);
    end
end


function index = sample_discrete(probabilities)
    cumulative = cumsum(probabilities(:));
    pick = rand();
    index = find(cumulative >= pick, 1, 'first');
    if isempty(index)
        index = numel(probabilities);
    end
end


function distances = pairwise_squared_distance(features, centroids)
    numPoints = size(features, 1);
    k = size(centroids, 1);
    distances = zeros(numPoints, k);
    for idx = 1:k
        diff = features - centroids(idx, :);
        distances(:, idx) = sum(diff .^ 2, 2);
    end
end


function clusterSignals = build_cluster_signals(segmentAudio, labels, k)
    clusterSignals = cell(k, 1);
    for clusterIdx = 1:k
        indices = find(labels == clusterIdx);
        if isempty(indices)
            clusterSignals{clusterIdx} = 0;
        else
            concatenated = [];
            for idx = 1:numel(indices)
                concatenated = [concatenated; segmentAudio{indices(idx)}(:)]; %#ok<AGROW>
            end
            clusterSignals{clusterIdx} = normalize_signal(concatenated);
        end
    end
end


function score = average_log_likelihood(signal, model, fs)
    featureMatrix = build_frame_feature_matrix(signal, fs);
    meanVector = model.Mean;
    varVector = model.Var;
    diffMatrix = featureMatrix - meanVector;
    logLikelihood = -0.5 .* sum(log(2.0 .* pi .* varVector)) ...
        - 0.5 .* sum((diffMatrix .^ 2) ./ varVector, 2);
    score = mean(logLikelihood);
end


function [assignment, bestTotal] = best_unique_assignment(scoreMatrix, referenceNames)
    numClusters = size(scoreMatrix, 1);
    referenceIds = 1:numel(referenceNames);
    permutationMatrix = perms(referenceIds);
    bestTotal = -inf;
    assignment = cell(numClusters, 2);
    for permIdx = 1:size(permutationMatrix, 1)
        candidateIds = permutationMatrix(permIdx, 1:numClusters);
        total = 0.0;
        for clusterIdx = 1:numClusters
            total = total + scoreMatrix(clusterIdx, candidateIds(clusterIdx));
        end
        if total > bestTotal
            bestTotal = total;
            for clusterIdx = 1:numClusters
                assignment{clusterIdx, 1} = clusterIdx;
                assignment{clusterIdx, 2} = referenceNames{candidateIds(clusterIdx)};
            end
        end
    end
end


function candidate = choose_best_candidate(candidates, tolerance)
    meanScores = zeros(1, numel(candidates));
    for idx = 1:numel(candidates)
        meanScores(idx) = candidates{idx}.MeanScore;
    end
    bestMean = max(meanScores);
    near = {};
    for idx = 1:numel(candidates)
        if (bestMean - candidates{idx}.MeanScore) <= tolerance
            near{end + 1} = candidates{idx}; %#ok<AGROW>
        end
    end
    rankMatrix = zeros(numel(near), 3);
    for idx = 1:numel(near)
        rankMatrix(idx, :) = [near{idx}.NumClusters, near{idx}.AvgMargin, near{idx}.MeanScore];
    end
    [~, order] = sortrows(rankMatrix, [-1, -2, -3]);
    candidate = near{order(1)};
end


function [turnRows, speakerRows] = write_turn_outputs(outputDirs, segments, labels, assignment, ...
        scoreMatrix, referenceNames, segmentFeatures, segmentAudio, fs)
    turnRows = struct([]);
    speakerAudioMap = containers.Map('KeyType', 'char', 'ValueType', 'any');
    for idx = 1:size(segments, 1)
        clusterId = labels(idx);
        speakerName = assignment{clusterId, 2};
        safeSpeaker = safe_name_stem(speakerName);
        fileName = sprintf('turn_%02d_%s.wav', idx, safeSpeaker);
        clipPath = fullfile(outputDirs.Turns, fileName);
        clipAudio = fade_edges(segmentAudio{idx}, fs, 0.008);
        audiowrite(clipPath, clipAudio, fs);

        if ~isKey(speakerAudioMap, speakerName)
            speakerAudioMap(speakerName) = {clipAudio};
        else
            existing = speakerAudioMap(speakerName);
            existing{end + 1} = clipAudio;
            speakerAudioMap(speakerName) = existing;
        end

        clusterScores = scoreMatrix(clusterId, :);
        [sortedScores, sortedOrder] = sort(clusterScores, 'descend');
        matchMargin = inf;
        if numel(sortedScores) > 1
            matchMargin = sortedScores(1) - sortedScores(2);
        end

        turnRows(idx).TurnID = idx; %#ok<AGROW>
        turnRows(idx).FileName = fileName;
        turnRows(idx).Speaker = speakerName;
        turnRows(idx).StartTimeS = round(segments(idx, 1), 3);
        turnRows(idx).EndTimeS = round(segments(idx, 2), 3);
        turnRows(idx).ClipDurationS = round(segments(idx, 2) - segments(idx, 1), 3);
        turnRows(idx).ClusterID = clusterId;
        turnRows(idx).BestMatchName = referenceNames{sortedOrder(1)};
        turnRows(idx).MatchScore = round(clusterScores(sortedOrder(1)), 3);
        turnRows(idx).MatchMargin = round(matchMargin, 3);
        turnRows(idx).LogRmsRatio = round(segmentFeatures(idx, 1), 5);
        turnRows(idx).DelayMs = round(segmentFeatures(idx, 3), 5);
        turnRows(idx).SpectralCentroidKHz = round(segmentFeatures(idx, 5), 5);
    end

    speakerKeys = sort(keys(speakerAudioMap));
    speakerRows = struct([]);
    for idx = 1:numel(speakerKeys)
        speakerName = speakerKeys{idx};
        chunks = speakerAudioMap(speakerName);
        merged = [];
        for chunkIdx = 1:numel(chunks)
            merged = [merged; chunks{chunkIdx}(:)]; %#ok<AGROW>
        end
        merged = normalize_signal(merged);
        fileName = sprintf('%s_all_turns.wav', safe_name_stem(speakerName));
        pathValue = fullfile(outputDirs.Speakers, fileName);
        audiowrite(pathValue, merged, fs);

        speakerRows(idx).Speaker = speakerName; %#ok<AGROW>
        speakerRows(idx).FileName = fileName;
        speakerRows(idx).SpeechDurationS = round(numel(merged) / fs, 3);
        speakerRows(idx).Turns = numel(chunks);
    end
end


function y = fade_edges(x, fs, fadeSeconds)
    x = x(:);
    y = x;
    fade = min(round(fadeSeconds * fs), floor(numel(x) / 4));
    if fade > 1
        ramp = linspace(0, 1, fade)';
        y(1:fade) = y(1:fade) .* ramp;
        y(end - fade + 1:end) = y(end - fade + 1:end) .* flipud(ramp);
    end
end


function stem = safe_name_stem(name)
    stem = regexprep(name, '[^A-Za-z0-9._-]+', '_');
    stem = regexprep(stem, '^[_\.]+|[_\.]+$', '');
    if isempty(stem)
        stem = 'speaker';
    end
end


function summary = build_summary(mic1Path, mic2Path, referenceNames, combinedPath, ...
        turnRows, speakerRows, candidate, inactiveSpeakers, xlsxWorked)
    summary = struct();
    summary.pipeline = 'matlab_sas_turn_pipeline';
    summary.sas_concepts_used = { ...
        'superposition for microphone mixing', ...
        'discrete-time sampling at 16 kHz', ...
        'short-time energy based speech detection', ...
        'Hamming windowing for frame analysis', ...
        'cross-correlation delay features', ...
        'Fourier / cepstral template matching', ...
        'statistical clustering of speaking turns'};
    summary.inputs = struct( ...
        'mic1', mic1Path, ...
        'mic2', mic2Path, ...
        'reference_speakers', {referenceNames});
    summary.outputs = struct( ...
        'combined_wav', combinedPath, ...
        'turn_count', numel(turnRows), ...
        'speaker_count_selected', candidate.NumClusters, ...
        'active_speakers', {extract_field_values(speakerRows, 'Speaker')}, ...
        'inactive_dataset_speakers', {inactiveSpeakers}, ...
        'xlsx_written', xlsxWorked, ...
        'total_speech_duration_s', round(sum([turnRows.ClipDurationS]), 3));
    summary.selection_metrics = struct( ...
        'mean_assignment_score', round(candidate.MeanScore, 4), ...
        'avg_margin', round(candidate.AvgMargin, 4), ...
        'min_margin', round(candidate.MinMargin, 4));
    summary.turns = turnRows;
    summary.speaker_clips = speakerRows;
    summary.speaker_timeline = build_speaker_timeline(turnRows, speakerRows);
end


function timeline = build_speaker_timeline(turnRows, speakerRows)
    % Returns a struct summarising per-speaker totals and an ordered turn list.
    timeline = struct();
    timeline.ordered_turns = cell(numel(turnRows), 1);
    for idx = 1:numel(turnRows)
        t = turnRows(idx);
        timeline.ordered_turns{idx} = sprintf('Turn %02d  [%6.2fs - %6.2fs]  dur=%.2fs  Speaker: %s', ...
            t.TurnID, t.StartTimeS, t.EndTimeS, t.ClipDurationS, t.Speaker);
    end

    timeline.per_speaker = struct([]);
    for idx = 1:numel(speakerRows)
        s = speakerRows(idx);
        timeline.per_speaker(idx).Speaker = s.Speaker;
        timeline.per_speaker(idx).Turns = s.Turns;
        timeline.per_speaker(idx).TotalSpeechS = s.SpeechDurationS;
        % Collect individual turn start/end times for this speaker
        mask = strcmp({turnRows.Speaker}, s.Speaker);
        spkTurns = turnRows(mask);
        intervals = cell(1, numel(spkTurns));
        for tIdx = 1:numel(spkTurns)
            intervals{tIdx} = sprintf('[%.2f-%.2f]', spkTurns(tIdx).StartTimeS, spkTurns(tIdx).EndTimeS);
        end
        timeline.per_speaker(idx).Intervals = strjoin(intervals, '  ');
    end
end


function values = extract_field_values(structRows, fieldName)
    values = cell(1, numel(structRows));
    for idx = 1:numel(structRows)
        values{idx} = structRows(idx).(fieldName);
    end
end


function write_summary_json(pathValue, summary)
    jsonText = '';
    try
        jsonText = jsonencode(summary, 'PrettyPrint', true);
    catch
        jsonText = jsonencode(summary);
    end
    fileId = fopen(pathValue, 'w');
    if fileId < 0
        error('Could not open %s for writing.', pathValue);
    end
    cleaner = onCleanup(@() fclose(fileId));
    fwrite(fileId, jsonText, 'char');
end


function render_waveform_plot(pathValue, mic1, mic2, segments, labels, assignment, fs)
    fig = figure('Visible', 'off', 'Color', 'w', 'Position', [100, 100, 1400, 800]);
    cleanupFigure = onCleanup(@() close(fig));
    colors = lines(max(labels));
    time1 = (0:numel(mic1) - 1) ./ fs;
    time2 = (0:numel(mic2) - 1) ./ fs;

    subplot(2, 1, 1);
    hold on;
    title('Mic 1 With Labeled Turns');
    for idx = 1:size(segments, 1)
        color = colors(labels(idx), :);
        patch([segments(idx, 1), segments(idx, 2), segments(idx, 2), segments(idx, 1)], ...
              [-1.05, -1.05, 1.05, 1.05], color, 'FaceAlpha', 0.12, 'EdgeColor', 'none');
        text(segments(idx, 1), 0.9 - 0.1 * mod(idx, 5), assignment{labels(idx), 2}, ...
            'Color', color, 'FontSize', 8);
    end
    plot(time1, mic1, 'k');
    ylim([-1.05, 1.05]);
    xlabel('Time (s)');
    ylabel('Amplitude');
    hold off;

    subplot(2, 1, 2);
    hold on;
    title('Mic 2 With Labeled Turns');
    for idx = 1:size(segments, 1)
        color = colors(labels(idx), :);
        patch([segments(idx, 1), segments(idx, 2), segments(idx, 2), segments(idx, 1)], ...
              [-1.05, -1.05, 1.05, 1.05], color, 'FaceAlpha', 0.12, 'EdgeColor', 'none');
        text(segments(idx, 1), 0.9 - 0.1 * mod(idx, 5), assignment{labels(idx), 2}, ...
            'Color', color, 'FontSize', 8);
    end
    plot(time2, mic2, 'k');
    ylim([-1.05, 1.05]);
    xlabel('Time (s)');
    ylabel('Amplitude');
    hold off;

    saveas(fig, pathValue);
end


function render_cluster_plot(pathValue, features, labels, assignment)
    fig = figure('Visible', 'off', 'Color', 'w', 'Position', [100, 100, 900, 650]);
    cleanupFigure = onCleanup(@() close(fig));
    hold on;
    colors = lines(max(labels));
    for idx = 1:max(labels)
        mask = labels == idx;
        scatter(features(mask, 1), features(mask, 2), 80, ...
            'MarkerFaceColor', colors(idx, :), ...
            'MarkerEdgeColor', 'k', ...
            'DisplayName', assignment{idx, 2});
    end
    xlabel('log(RMS mic1 / RMS mic2)');
    ylabel('log(RMS mic1 * RMS mic2)');
    title('Speaker Clusters');
    legend('Location', 'bestoutside');
    grid on;
    hold off;
    saveas(fig, pathValue);
end
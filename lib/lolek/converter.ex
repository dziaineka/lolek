defmodule Lolek.Converter do
  @moduledoc """
  This module is responsible for converting files to the required by telegram format.
  """
  require Logger
  @compressed_name "compressed.mp4"
  @telegram_photo_extensions ~w(.jpg .jpeg .png)
  # The part of the upload request size that the videos get when they are encoded
  # again to fit in one request.
  @fit_budget_percent 95
  # Below this video bitrate, a video is omitted and not encoded to fit.
  @min_fit_video_kbps 150

  @type h264_encoder :: :software | {:vaapi, String.t()} | {:qsv, String.t()}

  @spec adapt_to_telegram(Lolek.File.file_state()) ::
          {:ok, Lolek.File.file_state()} | {:error, term()}
  def adapt_to_telegram({:downloaded_media, cache_root, files}) do
    case prepare_media_files(cache_root, files) do
      {[], errors} ->
        {:error, media_preparation_error(errors)}

      {prepared_files, _errors} ->
        {:ok, {:prepared_media, cache_root, fit_upload(prepared_files)}}
    end
  end

  def adapt_to_telegram(another_file_state) do
    {:ok, another_file_state}
  end

  # A video encode uses many CPU threads, so the videos are prepared one after another.
  # The other files are prepared in parallel, at the same time as the videos.
  @spec prepare_media_files(String.t(), [String.t()]) :: {[String.t()], [term()]}
  defp prepare_media_files(cache_root, files) do
    {videos, other_files} = Enum.split_with(files, &Lolek.GalleryDownloader.video_file?/1)

    results =
      [videos | Enum.map(other_files, &[&1])]
      |> Enum.reject(&(&1 == []))
      |> Lolek.ProcessingDeadline.parallel_map(
        fn job -> Enum.map(job, &{&1, prepare_media_file(cache_root, &1)}) end,
        System.schedulers_online()
      )
      |> Enum.flat_map(fn
        {:error, :processing_deadline_exceeded} -> []
        job_results -> job_results
      end)
      |> Map.new()

    files
    |> Enum.reduce({[], []}, fn file_path, {prepared_files, errors} ->
      case Map.get(results, file_path, {:error, :processing_deadline_exceeded}) do
        {:ok, prepared_path} ->
          {[prepared_path | prepared_files], errors}

        {:error, reason} ->
          relative_path = Path.relative_to(file_path, cache_root)
          Logger.warning("Omitting media #{relative_path}: #{inspect(reason)}")
          {prepared_files, [reason | errors]}
      end
    end)
    |> then(fn {prepared_files, errors} ->
      {Enum.reverse(prepared_files), Enum.reverse(errors)}
    end)
  end

  @spec media_preparation_error([term()]) :: :too_big_media | :no_usable_media_files
  defp media_preparation_error([_ | _] = errors) do
    if Enum.all?(errors, &(&1 == :too_big_media)) do
      :too_big_media
    else
      :no_usable_media_files
    end
  end

  defp media_preparation_error([]), do: :no_usable_media_files

  @spec prepare_media_file(String.t(), String.t()) :: {:ok, String.t()} | {:error, term()}
  defp prepare_media_file(cache_root, file_path) do
    cond do
      Lolek.GalleryDownloader.video_file?(file_path) ->
        prepare_video(file_path, prepared_video_path(cache_root, file_path))

      convertible_image?(file_path) ->
        prepare_image(file_path, prepared_image_path(file_path))

      true ->
        with :ok <- ensure_telegram_file_size(file_path) do
          {:ok, file_path}
        end
    end
  end

  @spec convertible_image?(String.t()) :: boolean()
  defp convertible_image?(file_path) do
    ext = file_path |> Path.extname() |> String.downcase()

    Lolek.GalleryDownloader.image_file?(file_path) and
      ext not in @telegram_photo_extensions and ext != ".gif"
  end

  @spec prepared_image_path(String.t()) :: String.t()
  defp prepared_image_path(file_path) do
    file_path <> ".telegram.jpg"
  end

  @spec prepare_image(String.t(), String.t()) :: {:ok, String.t()} | {:error, term()}
  defp prepare_image(file_path, prepared_path) do
    with :ok <- convert_image(file_path, prepared_path),
         :ok <- remove_encoded_source(file_path, prepared_path) do
      {:ok, prepared_path}
    end
  end

  @spec convert_image(String.t(), String.t()) :: :ok | {:error, term()}
  defp convert_image(file_path, prepared_path) do
    args = ["-y", "-i", file_path, "-q:v", "2", prepared_path]

    case Lolek.Command.run("ffmpeg", args,
           timeout: command_timeout(:convert_command_timeout_seconds)
         ) do
      {:ok, result} ->
        Logger.info("Converted image to JPEG: #{inspect(result)}")

        case ensure_telegram_file_size(prepared_path) do
          :ok ->
            :ok

          {:error, _reason} = error ->
            File.rm(prepared_path)
            error
        end

      {:error, error} ->
        Logger.error("Error when converting image: #{inspect(error)}")
        File.rm(prepared_path)
        {:error, error}
    end
  end

  @spec prepared_video_path(String.t(), String.t()) :: String.t()
  defp prepared_video_path(cache_root, file_path) do
    if Path.dirname(file_path) == cache_root do
      Path.join(cache_root, @compressed_name)
    else
      file_path <> ".telegram.mp4"
    end
  end

  @spec prepare_video(String.t(), String.t()) :: {:ok, String.t()} | {:error, term()}
  defp prepare_video(file_path, prepared_path) do
    with {:ok, strategy, duration} <- video_preparation_strategy(file_path) do
      case strategy do
        :passthrough ->
          {:ok, file_path}

        :compress ->
          prepare_encoded_video(file_path, prepared_path, duration)

        {:remux, audio_codec, fallback} ->
          prepare_remuxed_video(file_path, prepared_path, audio_codec, fallback, duration)
      end
    end
  end

  # An H.264 video in another container (for example MKV from YouTube) or with other
  # audio needs only a new container. The video stream is copied, which takes much less
  # CPU than an encode. When the remux fails, the video is encoded as before.
  @spec prepare_remuxed_video(
          String.t(),
          String.t(),
          String.t() | nil,
          :compress | :too_big_media,
          non_neg_integer()
        ) ::
          {:ok, String.t()} | {:error, term()}
  defp prepare_remuxed_video(file_path, prepared_path, audio_codec, fallback, duration) do
    case remux_video(file_path, prepared_path, audio_codec) do
      :ok ->
        with :ok <- remove_encoded_source(file_path, prepared_path) do
          {:ok, prepared_path}
        end

      {:error, reason} ->
        Logger.warning("Remux to MP4 failed: #{inspect(reason)}")
        File.rm(prepared_path)

        case fallback do
          :compress -> prepare_encoded_video(file_path, prepared_path, duration)
          :too_big_media -> {:error, :too_big_media}
        end
    end
  end

  @spec remux_video(String.t(), String.t(), String.t() | nil) :: :ok | {:error, term()}
  defp remux_video(file_path, prepared_path, audio_codec) do
    audio_args =
      if audio_codec == "aac", do: ["-c:a", "copy"], else: ["-c:a", "aac", "-b:a", "128k"]

    args =
      ["-y", "-i", file_path, "-map", "0:v:0", "-map", "0:a:0?", "-c:v", "copy"] ++
        audio_args ++ ["-movflags", "+faststart", prepared_path]

    with {:ok, _result} <-
           Lolek.Command.run("ffmpeg", args,
             timeout: command_timeout(:convert_command_timeout_seconds)
           ),
         :ok <- ensure_telegram_file_size(prepared_path) do
      Logger.info("Remuxed video to MP4: #{Path.basename(prepared_path)}")
      :ok
    end
  end

  @spec prepare_encoded_video(String.t(), String.t(), non_neg_integer()) ::
          {:ok, String.t()} | {:error, term()}
  defp prepare_encoded_video(file_path, prepared_path, duration) do
    with :ok <- encode_video(file_path, prepared_path, duration),
         :ok <- remove_encoded_source(file_path, prepared_path) do
      {:ok, prepared_path}
    end
  end

  @type video_strategy ::
          :compress | :passthrough | {:remux, String.t() | nil, :compress | :too_big_media}

  # One ffprobe run gives the duration and the codecs. The encode uses the duration too.
  @spec video_preparation_strategy(String.t()) ::
          {:ok, video_strategy(), non_neg_integer()} | {:error, term()}
  defp video_preparation_strategy(file_path) do
    with {:ok, file_size} <- Lolek.File.file_size(file_path),
         {:ok, %{duration: duration} = probe} when is_integer(duration) <-
           Lolek.File.probe_video(file_path) do
      case encoding_strategy(file_path, file_size, probe) do
        :too_big_media -> {:error, :too_big_media}
        strategy -> {:ok, strategy, duration}
      end
    else
      {:error, _reason} = error -> error
      _probe_error -> {:error, :video_duration}
    end
  end

  @spec encoding_strategy(String.t(), non_neg_integer(), Lolek.File.video_probe()) ::
          video_strategy() | :too_big_media
  defp encoding_strategy(file_path, file_size, %{duration: duration} = probe) do
    # A codec change can grow even a small source, so always budget the output.
    fallback =
      if compressible_file?(file_size) and compressible_duration?(duration),
        do: :compress,
        else: :too_big_media

    video_codec = if within_encoding_budget?(file_size), do: probe.video_codec

    case video_codec do
      "h264" ->
        if mp4?(file_path), do: :passthrough, else: {:remux, probe.audio_codec, fallback}

      _ ->
        fallback
    end
  end

  @spec mp4?(String.t()) :: boolean()
  defp mp4?(file_path), do: Path.extname(file_path) |> String.downcase() == ".mp4"

  @spec within_encoding_budget?(non_neg_integer()) :: boolean()
  defp within_encoding_budget?(file_size) do
    video_budget = Application.fetch_env!(:lolek, :max_video_size_to_send_to_telegram)
    audio_budget = Application.fetch_env!(:lolek, :max_audio_size_to_send_to_telegram)

    file_size <= video_budget + audio_budget
  end

  @spec compressible_file?(non_neg_integer()) :: boolean()
  defp compressible_file?(file_size) do
    file_size <= Application.fetch_env!(:lolek, :max_file_size_to_compress)
  end

  @spec compressible_duration?(non_neg_integer()) :: boolean()
  defp compressible_duration?(duration) do
    duration <= Application.fetch_env!(:lolek, :max_duration_to_compress)
  end

  @spec encode_video(String.t(), String.t(), non_neg_integer()) :: :ok | {:error, term()}
  defp encode_video(file_path, prepared_path, duration) do
    case encode_with_h264(file_path, prepared_path, duration) do
      :ok ->
        case ensure_telegram_file_size(prepared_path) do
          :ok ->
            :ok

          {:error, _reason} = error ->
            File.rm(prepared_path)
            error
        end

      {:error, error} ->
        Logger.error("Error when encoding video: #{inspect(error)}")
        File.rm(prepared_path)
        {:error, error}
    end
  end

  @spec encode_with_h264(String.t(), String.t(), non_neg_integer()) ::
          :ok | {:error, term()}
  defp encode_with_h264(file_path, new_file_path, duration) do
    max_sizes =
      {Application.fetch_env!(:lolek, :max_video_size_to_send_to_telegram),
       Application.fetch_env!(:lolek, :max_audio_size_to_send_to_telegram)}

    with {:ok, bitrates} <- calculate_target_bitrates(duration, max_sizes) do
      encode_with_bitrates(file_path, new_file_path, bitrates)
    end
  end

  @spec encode_with_bitrates(String.t(), String.t(), bitrates()) :: :ok | {:error, term()}
  defp encode_with_bitrates(file_path, new_file_path, bitrates) do
    with {:ok, encoder} <- h264_encoder() do
      case encode_with_encoder(file_path, new_file_path, encoder, bitrates) do
        {:error, reason} when is_tuple(encoder) ->
          Logger.warning(
            "Hardware encoder #{encoder_name(encoder)} failed: #{inspect(reason)}. Retrying with libx264"
          )

          File.rm(new_file_path)
          encode_with_encoder(file_path, new_file_path, :software, bitrates)

        result ->
          result
      end
    end
  end

  @type bitrates :: {video :: String.t(), audio :: String.t()}

  @spec encode_with_encoder(String.t(), String.t(), h264_encoder(), bitrates()) ::
          :ok | {:error, term()}
  defp encode_with_encoder(file_path, new_file_path, encoder, bitrates) do
    args = build_encode_args(file_path, new_file_path, encoder, bitrates)

    case Lolek.Command.run("ffmpeg", args,
           timeout: command_timeout(:convert_command_timeout_seconds)
         ) do
      {:ok, result} ->
        Logger.info("Encoded video with #{encoder_name(encoder)}: #{inspect(result)}")
        :ok

      {:error, error} ->
        {:error, error}
    end
  end

  @spec build_encode_args(String.t(), String.t(), h264_encoder(), bitrates()) :: [String.t()]
  defp build_encode_args(file_path, new_file_path, :software, {video_bitrate, audio_bitrate}) do
    # One-pass encoding with target bitrate
    [
      "-y",
      "-threads",
      "4",
      "-i",
      file_path,
      "-vf",
      scale_filter(video_bitrate),
      "-c:v",
      "libx264",
      # veryfast takes about 40% less CPU than fast for -0.5 VMAF at the same
      # bitrate (measured on 60-280 s 1080p clips).
      "-preset",
      "veryfast",
      "-tune",
      "fastdecode",
      "-threads",
      "4",
      "-profile:v",
      "baseline",
      "-level",
      "3.0",
      "-pix_fmt",
      "yuv420p",
      "-b:v",
      video_bitrate,
      "-c:a",
      "aac",
      "-b:a",
      audio_bitrate,
      "-movflags",
      "+faststart",
      new_file_path
    ]
  end

  defp build_encode_args(
         file_path,
         new_file_path,
         {:vaapi, device},
         {video_bitrate, audio_bitrate}
       ) do
    [
      "-y",
      "-hwaccel",
      "vaapi",
      "-hwaccel_device",
      device,
      "-hwaccel_output_format",
      "vaapi",
      "-vaapi_device",
      device,
      "-i",
      file_path,
      "-vf",
      "format=nv12,hwupload",
      "-c:v",
      "h264_vaapi",
      "-profile:v",
      "constrained_baseline",
      "-level",
      "3.0",
      "-b:v",
      video_bitrate,
      "-c:a",
      "aac",
      "-b:a",
      audio_bitrate,
      "-movflags",
      "+faststart",
      new_file_path
    ]
  end

  defp build_encode_args(file_path, new_file_path, {:qsv, device}, {video_bitrate, audio_bitrate}) do
    [
      "-y",
      "-init_hw_device",
      "qsv=hw,child_device=#{device},child_device_type=vaapi",
      "-filter_hw_device",
      "hw",
      "-hwaccel",
      "qsv",
      "-hwaccel_device",
      "hw",
      "-hwaccel_output_format",
      "qsv",
      "-i",
      file_path,
      "-c:v",
      "h264_qsv",
      "-profile:v",
      "main",
      "-b:v",
      video_bitrate,
      "-c:a",
      "aac",
      "-b:a",
      audio_bitrate,
      "-movflags",
      "+faststart",
      new_file_path
    ]
  end

  # The long side of the output is at most 1920 px. Below 3 Mbit/s it is at most
  # 1280 px: at these bitrates 720p gives the same or better quality than 1080p and
  # takes less CPU. The filter does not make a video larger.
  @scale_bitrate_threshold_kbps 3000

  @spec scale_filter(String.t()) :: String.t()
  defp scale_filter(video_bitrate) do
    max_side =
      case Integer.parse(video_bitrate) do
        {kbps, "k"} when kbps < @scale_bitrate_threshold_kbps -> 1280
        _ -> 1920
      end

    "scale=w='min(iw,#{max_side})':h='min(ih,#{max_side})'" <>
      ":force_original_aspect_ratio=decrease:force_divisible_by=2"
  end

  @spec h264_encoder() :: {:ok, h264_encoder()} | {:error, term()}
  defp h264_encoder do
    case Application.fetch_env!(:lolek, :hw_acceleration) do
      "none" ->
        {:ok, :software}

      "vaapi" ->
        {:ok, {:vaapi, Application.fetch_env!(:lolek, :hw_device)}}

      "qsv" ->
        {:ok, {:qsv, Application.fetch_env!(:lolek, :hw_device)}}

      value ->
        {:error, {:unsupported_hw_acceleration, value}}
    end
  end

  @spec encoder_name(h264_encoder()) :: String.t()
  defp encoder_name(:software), do: "libx264"
  defp encoder_name({:vaapi, _device}), do: "h264_vaapi"
  defp encoder_name({:qsv, _device}), do: "h264_qsv"

  @spec calculate_target_bitrates(non_neg_integer(), {non_neg_integer(), non_neg_integer()}) ::
          {:ok, bitrates()} | {:error, :invalid_video_duration}
  defp calculate_target_bitrates(0, _max_sizes), do: {:error, :invalid_video_duration}

  defp calculate_target_bitrates(duration, {max_video_size, max_audio_size}) do
    {video_bitrate, audio_bitrate} = target_kbps(duration, {max_video_size, max_audio_size})
    {:ok, {"#{video_bitrate}k", "#{audio_bitrate}k"}}
  end

  @spec target_kbps(pos_integer(), {non_neg_integer(), non_neg_integer()}) ::
          {non_neg_integer(), non_neg_integer()}
  defp target_kbps(duration, {max_video_size, max_audio_size}) do
    video_bitrate = (max_video_size * 8 / duration / 1000) |> round()
    audio_bitrate = (max_audio_size * 8 / duration / 1000) |> round()

    # Cap video bitrate to prevent quality issues
    # Most content doesn't benefit from >10 Mbps
    {min(video_bitrate, 10_000), min(audio_bitrate, 128)}
  end

  # A rich message sends all its uploads in one request, and Telegram rejects a large
  # request (HTTP 413). When the files are too large for one request, the videos share
  # the request size at the same bitrate, and they are encoded again. Then the files
  # that still do not fit are omitted.
  @spec fit_upload([String.t()]) :: [String.t()]
  defp fit_upload(files) do
    limit = Lolek.UploadBudget.limit()
    sizes = file_sizes(files)

    if Lolek.UploadBudget.enabled?() and total_size(sizes) > limit do
      Logger.info(
        "Media files have #{total_size(sizes)} bytes, above the upload request limit of " <>
          "#{limit} bytes; making the videos smaller"
      )

      shrink_videos(sizes, limit)
      omit_over_limit(file_sizes(files), limit)
    else
      files
    end
  end

  @spec shrink_videos([{String.t(), non_neg_integer()}], pos_integer()) :: :ok
  defp shrink_videos(sizes, limit) do
    {videos, fixed_sizes} =
      Enum.reduce(sizes, {[], []}, fn {path, size}, {videos, fixed_sizes} ->
        case shrinkable_video(path, size) do
          {:ok, video} -> {[video | videos], fixed_sizes}
          :error -> {videos, [size | fixed_sizes]}
        end
      end)

    # The encoders do not hit the target bitrate exactly, and the request has a
    # multipart overhead.
    budget = div((limit - Enum.sum(fixed_sizes)) * @fit_budget_percent, 100)
    targets = Lolek.UploadBudget.video_targets(videos, budget)

    videos
    |> Enum.reverse()
    |> Enum.each(fn video ->
      case Map.fetch(targets, video.path) do
        {:ok, target_size} -> shrink_video(video, target_size)
        :error -> :ok
      end
    end)
  end

  @spec shrinkable_video(String.t(), non_neg_integer()) ::
          {:ok, Lolek.UploadBudget.video()} | :error
  defp shrinkable_video(path, size) do
    with true <- Lolek.GalleryDownloader.video_file?(path),
         true <- compressible_file?(size),
         {:ok, duration} when duration > 0 <- Lolek.File.get_video_duration(path),
         true <- compressible_duration?(duration) do
      {:ok, %{path: path, size: size, duration: duration}}
    else
      _ -> :error
    end
  end

  # The smaller video replaces the file, so the file list does not change.
  @spec shrink_video(Lolek.UploadBudget.video(), integer()) :: :ok
  defp shrink_video(%{path: path, duration: duration}, target_size) do
    max_video_size = Application.fetch_env!(:lolek, :max_video_size_to_send_to_telegram)
    max_audio_size = Application.fetch_env!(:lolek, :max_audio_size_to_send_to_telegram)
    target_size = max(target_size, 0)
    video_size = div(target_size * max_video_size, max_video_size + max_audio_size)
    sizes = {video_size, target_size - video_size}
    {video_kbps, _audio_kbps} = target_kbps(duration, sizes)
    shrunk_path = path <> ".fit.mp4"

    result =
      with :ok <- check_fit_bitrate(video_kbps),
           {:ok, bitrates} <- calculate_target_bitrates(duration, sizes),
           :ok <- encode_with_bitrates(path, shrunk_path, bitrates) do
        File.rename(shrunk_path, path)
      end

    case result do
      :ok ->
        Logger.info("Encoded #{Path.basename(path)} again to fit the upload request")

      {:error, reason} ->
        File.rm(shrunk_path)

        Logger.warning(
          "Could not make #{Path.basename(path)} smaller for the upload request: " <>
            inspect(reason)
        )
    end

    :ok
  end

  @spec check_fit_bitrate(integer()) :: :ok | {:error, {:video_bitrate_too_low, integer()}}
  defp check_fit_bitrate(video_kbps) when video_kbps >= @min_fit_video_kbps, do: :ok
  defp check_fit_bitrate(video_kbps), do: {:error, {:video_bitrate_too_low, video_kbps}}

  @spec omit_over_limit([{String.t(), non_neg_integer()}], pos_integer()) :: [String.t()]
  defp omit_over_limit(sizes, limit) do
    {kept, omitted} = Lolek.UploadBudget.take_within(sizes, limit)

    Enum.each(omitted, fn path ->
      Logger.warning("Omitting media #{Path.basename(path)}: above the upload request limit")
    end)

    kept
  end

  @spec file_sizes([String.t()]) :: [{String.t(), non_neg_integer()}]
  defp file_sizes(files) do
    Enum.map(files, fn path ->
      case Lolek.File.file_size(path) do
        {:ok, size} -> {path, size}
        _error -> {path, 0}
      end
    end)
  end

  @spec total_size([{String.t(), non_neg_integer()}]) :: non_neg_integer()
  defp total_size(sizes), do: sizes |> Enum.map(&elem(&1, 1)) |> Enum.sum()

  @spec ensure_telegram_file_size(String.t()) :: :ok | {:error, term()}
  defp ensure_telegram_file_size(file_path) do
    max_file_size_to_send_to_telegram =
      Application.fetch_env!(:lolek, :max_file_size_to_send_to_telegram)

    with {:ok, file_size} <- Lolek.File.file_size(file_path) do
      if file_size <= max_file_size_to_send_to_telegram do
        :ok
      else
        {:error, :too_big_media}
      end
    end
  end

  @spec remove_encoded_source(String.t(), String.t()) :: :ok | {:error, term()}
  defp remove_encoded_source(file_path, prepared_path) do
    case File.rm(file_path) do
      :ok ->
        :ok

      {:error, reason} ->
        File.rm(prepared_path)
        {:error, {:remove_original_failed, reason}}
    end
  end

  @spec command_timeout(atom()) :: pos_integer()
  defp command_timeout(config_key) do
    :lolek
    |> Application.fetch_env!(config_key)
    |> :timer.seconds()
  end
end

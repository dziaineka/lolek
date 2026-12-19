defmodule Lolek.Converter do
  @moduledoc """
  This module is responsible for converting files to the required by telegram format.
  """
  require Logger
  @compressed_name "compressed.mp4"
  @telegram_photo_extensions ~w(.jpg .jpeg .png)

  @type h264_encoder :: :software | {:vaapi, String.t()} | {:qsv, String.t()}

  @spec adapt_to_telegram(Lolek.File.file_state()) ::
          {:ok, Lolek.File.file_state()} | {:error, term()}
  def adapt_to_telegram({:downloaded_media, cache_root, files}) do
    case prepare_media_files(cache_root, files) do
      {[], errors} -> {:error, media_preparation_error(errors)}
      {prepared_files, _errors} -> {:ok, {:prepared_media, cache_root, prepared_files}}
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
    with {:ok, strategy} <- video_preparation_strategy(file_path) do
      case strategy do
        :passthrough ->
          {:ok, file_path}

        :compress ->
          prepare_encoded_video(file_path, prepared_path)

        {:remux, audio_codec, fallback} ->
          prepare_remuxed_video(file_path, prepared_path, audio_codec, fallback)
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
          :compress | :too_big_media
        ) ::
          {:ok, String.t()} | {:error, term()}
  defp prepare_remuxed_video(file_path, prepared_path, audio_codec, fallback) do
    case remux_video(file_path, prepared_path, audio_codec) do
      :ok ->
        with :ok <- remove_encoded_source(file_path, prepared_path) do
          {:ok, prepared_path}
        end

      {:error, reason} ->
        Logger.warning("Remux to MP4 failed: #{inspect(reason)}")
        File.rm(prepared_path)

        case fallback do
          :compress -> prepare_encoded_video(file_path, prepared_path)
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

  @spec prepare_encoded_video(String.t(), String.t()) ::
          {:ok, String.t()} | {:error, term()}
  defp prepare_encoded_video(file_path, prepared_path) do
    with :ok <- encode_video(file_path, prepared_path),
         :ok <- remove_encoded_source(file_path, prepared_path) do
      {:ok, prepared_path}
    end
  end

  @type video_strategy ::
          :compress | :passthrough | {:remux, String.t() | nil, :compress | :too_big_media}

  @spec video_preparation_strategy(String.t()) :: {:ok, video_strategy()} | {:error, term()}
  defp video_preparation_strategy(file_path) do
    with {:ok, file_size} <- Lolek.File.file_size(file_path),
         {:ok, duration} <- video_duration(file_path) do
      case encoding_strategy(file_path, file_size, duration) do
        :passthrough -> {:ok, :passthrough}
        :too_big_media -> {:error, :too_big_media}
        strategy -> {:ok, strategy}
      end
    end
  end

  @spec encoding_strategy(String.t(), non_neg_integer(), non_neg_integer()) ::
          video_strategy() | :too_big_media
  defp encoding_strategy(file_path, file_size, duration) do
    # A codec change can grow even a small source, so always budget the output.
    fallback =
      if compressible_file?(file_size) and compressible_duration?(duration),
        do: :compress,
        else: :too_big_media

    codecs = if within_encoding_budget?(file_size), do: stream_codecs(file_path), else: %{}

    case codecs do
      %{video: "h264"} ->
        if mp4?(file_path), do: :passthrough, else: {:remux, codecs[:audio], fallback}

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

  @spec encode_video(String.t(), String.t()) :: :ok | {:error, term()}
  defp encode_video(file_path, prepared_path) do
    case encode_with_h264(file_path, prepared_path) do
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

  @spec encode_with_h264(String.t(), String.t()) ::
          :ok | {:error, term()}
  defp encode_with_h264(file_path, new_file_path) do
    with {:ok, encoder} <- h264_encoder() do
      case encode_with_encoder(file_path, new_file_path, encoder) do
        {:error, reason} when is_tuple(encoder) ->
          Logger.warning(
            "Hardware encoder #{encoder_name(encoder)} failed: #{inspect(reason)}. Retrying with libx264"
          )

          File.rm(new_file_path)
          encode_with_encoder(file_path, new_file_path, :software)

        result ->
          result
      end
    end
  end

  @spec encode_with_encoder(String.t(), String.t(), h264_encoder()) ::
          :ok | {:error, term()}
  defp encode_with_encoder(file_path, new_file_path, encoder) do
    with {:ok, args} <- build_encode_args(file_path, new_file_path, encoder) do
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
  end

  @spec build_encode_args(String.t(), String.t(), h264_encoder()) ::
          {:ok, [String.t()]} | {:error, term()}
  defp build_encode_args(file_path, new_file_path, :software) do
    with {:ok, {video_bitrate, audio_bitrate}} <- calculate_target_bitrates(file_path) do
      # One-pass encoding with target bitrate
      {:ok,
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
       ]}
    end
  end

  defp build_encode_args(file_path, new_file_path, {:vaapi, device}) do
    with {:ok, {video_bitrate, audio_bitrate}} <- calculate_target_bitrates(file_path) do
      {:ok,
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
       ]}
    end
  end

  defp build_encode_args(file_path, new_file_path, {:qsv, device}) do
    with {:ok, {video_bitrate, audio_bitrate}} <- calculate_target_bitrates(file_path) do
      {:ok,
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
       ]}
    end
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

  # Returns the codec of the first video stream and of the first audio stream.
  @spec stream_codecs(String.t()) :: %{optional(:video | :audio) => String.t()}
  defp stream_codecs(file_path) do
    case Lolek.Command.run(
           "ffprobe",
           [
             "-v",
             "error",
             "-show_entries",
             "stream=codec_type,codec_name",
             "-of",
             "json",
             file_path
           ],
           timeout: command_timeout(:probe_command_timeout_seconds)
         ) do
      {:ok, result} ->
        result |> Keyword.get(:stdout, []) |> IO.iodata_to_binary() |> parse_stream_codecs()

      _ ->
        %{}
    end
  end

  @spec parse_stream_codecs(String.t()) :: %{optional(:video | :audio) => String.t()}
  defp parse_stream_codecs(output) do
    case Jason.decode(output) do
      {:ok, %{"streams" => streams}} when is_list(streams) ->
        Enum.reduce(streams, %{}, fn
          %{"codec_type" => type, "codec_name" => name}, codecs
          when type in ["video", "audio"] and is_binary(name) ->
            Map.put_new(codecs, String.to_existing_atom(type), name)

          _stream, codecs ->
            codecs
        end)

      _ ->
        %{}
    end
  end

  @spec calculate_target_bitrates(String.t()) ::
          {:ok, {String.t(), String.t()}} | {:error, term()}
  defp calculate_target_bitrates(file_path) do
    max_video_size = Application.fetch_env!(:lolek, :max_video_size_to_send_to_telegram)
    max_audio_size = Application.fetch_env!(:lolek, :max_audio_size_to_send_to_telegram)

    case video_duration(file_path) do
      {:ok, duration} when duration > 0 ->
        video_bitrate = (max_video_size * 8 / duration / 1000) |> round()
        audio_bitrate = (max_audio_size * 8 / duration / 1000) |> round()

        # Cap video bitrate to prevent quality issues
        # Most content doesn't benefit from >10 Mbps
        video_bitrate = min(video_bitrate, 10_000)
        audio_bitrate = min(audio_bitrate, 128)

        {:ok, {"#{video_bitrate}k", "#{audio_bitrate}k"}}

      {:ok, 0} ->
        {:error, :invalid_video_duration}

      error ->
        error
    end
  end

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

  @spec video_duration(String.t()) :: {:ok, non_neg_integer()} | {:error, :video_duration}
  defp video_duration(file_path) do
    case Lolek.File.get_video_duration(file_path) do
      {:ok, duration} -> {:ok, duration}
      :error -> {:error, :video_duration}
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

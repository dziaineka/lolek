defmodule Lolek.UploadBudget do
  @moduledoc """
  Calculates how the files of one rich message fit in one upload request. The Telegram
  Bot API server rejects a request above about 60 MB (HTTP 413), and a rich message
  sends all its uploads in one request.
  """

  @type video :: %{path: String.t(), size: non_neg_integer(), duration: pos_integer()}

  @doc """
  Returns true when the rich message uploads the files in its own request: there is
  no upload chat (`Lolek.UploadChat`) and no local Bot API server file uploads.
  """
  @spec enabled?() :: boolean()
  def enabled? do
    is_nil(Application.fetch_env!(:lolek, :upload_chat_id)) and
      not Application.fetch_env!(:lolek, :telegram_local_file_uploads)
  end

  @doc "Returns the maximum total size of the files in one upload request."
  @spec limit() :: pos_integer()
  def limit, do: Application.fetch_env!(:lolek, :max_upload_request_size)

  @doc """
  Shares `budget` bytes among the videos at the same bitrate. A video that is smaller
  than its share keeps its size, and the other videos get the remaining bytes. Returns
  the target sizes of the videos that must become smaller. A target can be zero or
  less when the budget is too small.
  """
  @spec video_targets([video()], integer()) :: %{String.t() => integer()}
  def video_targets([], _budget), do: %{}

  def video_targets(videos, budget) do
    total_duration = videos |> Enum.map(& &1.duration) |> Enum.sum()

    {fitting, larger} =
      Enum.split_with(videos, &(&1.size * total_duration <= budget * &1.duration))

    case fitting do
      [] ->
        Map.new(larger, &{&1.path, div(budget * &1.duration, total_duration)})

      _ ->
        fitting_size = fitting |> Enum.map(& &1.size) |> Enum.sum()
        video_targets(larger, budget - fitting_size)
    end
  end

  @doc """
  Keeps the files in their order while the total size stays within `limit`. A file
  that does not fit is omitted, and the next files can still fit. Returns the kept
  paths and the omitted paths.
  """
  @spec take_within([{String.t(), non_neg_integer()}], non_neg_integer()) ::
          {[String.t()], [String.t()]}
  def take_within(files, limit) do
    {kept, omitted, _total} =
      Enum.reduce(files, {[], [], 0}, fn {path, size}, {kept, omitted, total} ->
        if total + size <= limit,
          do: {[path | kept], omitted, total + size},
          else: {kept, [path | omitted], total}
      end)

    {Enum.reverse(kept), Enum.reverse(omitted)}
  end
end

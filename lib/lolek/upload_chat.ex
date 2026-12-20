defmodule Lolek.UploadChat do
  @moduledoc """
  Uploads media files to a private upload chat (`LOLEK_UPLOAD_CHAT_ID`) to get their
  Telegram file_ids. Then the rich message refers to the file_ids and does not upload
  the files, so the size of its request does not depend on the media.
  """

  @type call_telegram :: ((-> {:ok, term()} | {:error, term()}) ->
                            {:ok, term()} | {:error, term()})

  @doc "Returns the id of the upload chat, or nil when it is not configured."
  @spec chat_id() :: integer() | nil
  def chat_id, do: Application.fetch_env!(:lolek, :upload_chat_id)

  @doc """
  Sends one file to the upload chat and returns its file_id. The send method agrees
  with the block kind of `Lolek.RichPost.media_kind/1`, because a file_id is for one
  kind of media. `options` has the video width, height, and duration. `call_telegram`
  runs the Telegram request (for example, with the flood limit retries).
  """
  @spec upload(integer(), term(), String.t(), keyword(), call_telegram()) ::
          {:ok, String.t()} | {:error, term()}
  def upload(chat_id, source, ext, options, call_telegram) do
    kind = Lolek.RichPost.media_kind(ext)
    send_options = [disable_notification: true]

    send_fun =
      case kind do
        :video ->
          video_options =
            options
            |> Keyword.take([:width, :height, :duration])
            |> Keyword.put(:supports_streaming, true)

          fn -> Lolek.Telegram.send_video(chat_id, source, send_options ++ video_options) end

        :photo ->
          fn -> Lolek.Telegram.send_photo(chat_id, source, send_options) end

        :animation ->
          fn -> Lolek.Telegram.send_animation(chat_id, source, send_options) end

        :document ->
          fn -> Lolek.Telegram.send_document(chat_id, source, send_options) end
      end

    with {:ok, message} <- call_telegram.(send_fun) do
      case file_id(kind, message) do
        file_id when is_binary(file_id) -> {:ok, file_id}
        nil -> {:error, {:no_file_id, kind}}
      end
    end
  end

  @spec file_id(:animation | :video | :photo | :document, term()) :: String.t() | nil
  defp file_id(:video, %ExGram.Model.Message{video: %ExGram.Model.Video{file_id: id}}), do: id

  defp file_id(:photo, %ExGram.Model.Message{photo: [_ | _] = sizes}),
    do: List.last(sizes).file_id

  defp file_id(:animation, %ExGram.Model.Message{
         animation: %ExGram.Model.Animation{file_id: id}
       }),
       do: id

  defp file_id(:document, %ExGram.Model.Message{document: %ExGram.Model.Document{file_id: id}}),
    do: id

  defp file_id(_kind, _message), do: nil
end

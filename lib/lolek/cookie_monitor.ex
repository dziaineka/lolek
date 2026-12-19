defmodule Lolek.CookieMonitor do
  @moduledoc """
  Tells the admin when the cookies of a platform expire or when a site rejects them.
  One message tells about all affected platforms, at most one time in 24 hours.
  """

  use GenServer
  require Logger

  @check_interval :timer.hours(1)
  @alert_interval_seconds 24 * 60 * 60
  @state_file "cookie_alert.json"

  # Tool output that tells that the site did not accept the login.
  @auth_error_patterns [
    ~r/401 Unauthorized/i,
    ~r/HTTP Error 401/i,
    ~r/redirect to (the )?(home|login) page/i,
    ~r/login required/i,
    ~r/requires? (a )?login/i,
    ~r/authentication required/i,
    ~r/cookies are no longer valid/i,
    ~r/sign in to confirm/i
  ]

  @platform_names %{
    instagram: "Instagram",
    twitter: "X",
    youtube: "YouTube",
    facebook: "Facebook",
    tiktok: "TikTok",
    threads: "Threads",
    bluesky: "Bluesky"
  }

  @type state :: %{problems: %{atom() => String.t()}, last_alert_at: integer() | nil}

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Records a failed run of gallery-dl or yt-dlp with cookies. Only a failure that tells
  about a rejected login is a problem.
  """
  @spec report_failure(String.t() | nil, term(), GenServer.server()) :: :ok
  def report_failure(url, reason, server \\ __MODULE__) do
    platform = Lolek.Post.platform_from_url(url)

    with true <- platform != :generic,
         %Regex{} = pattern <- auth_error(reason) do
      [match | _] = Regex.run(pattern, failure_text(reason))
      GenServer.cast(server, {:problem, platform, "the site rejected the cookies (#{match})"})
    end

    :ok
  end

  @doc "Removes the known problems after the admin installed new cookies."
  @spec cookies_installed(GenServer.server()) :: :ok
  def cookies_installed(server \\ __MODULE__), do: GenServer.cast(server, :cookies_installed)

  @doc false
  @spec check_now(GenServer.server()) :: :ok
  def check_now(server \\ __MODULE__), do: GenServer.call(server, :check)

  @doc "Returns true when the text of a failure tells about a rejected login."
  @spec auth_error?(term()) :: boolean()
  def auth_error?(reason), do: auth_error(reason) != nil

  @spec auth_error(term()) :: Regex.t() | nil
  defp auth_error(reason) do
    text = failure_text(reason)
    Enum.find(@auth_error_patterns, &Regex.match?(&1, text))
  end

  @spec failure_text(term()) :: String.t()
  defp failure_text(reason) when is_binary(reason), do: reason
  defp failure_text(reason), do: inspect(reason, limit: :infinity, printable_limit: :infinity)

  @impl true
  def init(_opts) do
    :timer.send_interval(@check_interval, :check)
    send(self(), :check)
    {:ok, %{problems: %{}, last_alert_at: read_last_alert_at()}}
  end

  @impl true
  def handle_cast({:problem, platform, description}, state) do
    Logger.warning("Cookie problem for #{platform_name(platform)}: #{description}")
    {:noreply, maybe_alert(%{state | problems: Map.put(state.problems, platform, description)})}
  end

  def handle_cast(:cookies_installed, state) do
    # New cookies can have new problems. Tell about them without a wait.
    write_last_alert_at(nil)
    {:noreply, %{state | problems: %{}, last_alert_at: nil}}
  end

  @impl true
  def handle_info(:check, state), do: {:noreply, maybe_alert(state)}

  @impl true
  def handle_call(:check, _from, state), do: {:reply, :ok, maybe_alert(state)}

  @spec maybe_alert(state()) :: state()
  defp maybe_alert(state) do
    now = System.os_time(:second)
    problems = Map.merge(expiry_problems(), state.problems)

    if problems != %{} and alert_due?(state.last_alert_at, now) do
      case send_alert(problems) do
        :ok ->
          write_last_alert_at(now)
          # A site that still rejects the cookies gives a new problem with the next request.
          %{state | problems: %{}, last_alert_at: now}

        :error ->
          state
      end
    else
      state
    end
  end

  @spec alert_due?(integer() | nil, integer()) :: boolean()
  defp alert_due?(nil, _now), do: true
  defp alert_due?(last_alert_at, now), do: now - last_alert_at >= @alert_interval_seconds

  @spec expiry_problems() :: %{atom() => String.t()}
  defp expiry_problems do
    DateTime.utc_now()
    |> Lolek.Cookies.login_states()
    |> Enum.flat_map(fn
      {platform, {:expired, at}} ->
        [{platform, "the cookies expired on #{Date.to_string(at)}"}]

      {platform, {:expires_soon, at}} ->
        [{platform, "the cookies expire on #{Date.to_string(at)}"}]

      {_platform, {:ok, _at}} ->
        []
    end)
    |> Map.new()
  end

  @spec send_alert(%{atom() => String.t()}) :: :ok | :error
  defp send_alert(problems) do
    lines =
      problems
      |> Enum.sort_by(fn {platform, _description} -> platform_name(platform) end)
      |> Enum.map(fn {platform, description} ->
        "- #{platform_name(platform)}: #{description}."
      end)

    text =
      Enum.join(
        ["Lolek: the cookies of some sites do not work." | lines] ++
          [
            "",
            "Send a fresh cookies.txt file (Netscape format) to this chat. " <>
              "Lolek uses it immediately. Use separate accounts for the bot, not your personal accounts."
          ],
        "\n"
      )

    case Lolek.Telegram.send_message(Application.fetch_env!(:lolek, :admin_chat_id), text, []) do
      {:ok, _message} ->
        :ok

      {:error, reason} ->
        Logger.warning("Could not send the cookie alert to the admin: #{inspect(reason)}")
        :error
    end
  rescue
    error ->
      Logger.warning("Could not send the cookie alert to the admin: #{inspect(error)}")
      :error
  end

  @spec platform_name(atom()) :: String.t()
  defp platform_name(platform), do: Map.get(@platform_names, platform, to_string(platform))

  @spec state_path() :: String.t()
  defp state_path, do: Path.join(Lolek.Cookies.state_dir(), @state_file)

  @spec read_last_alert_at() :: integer() | nil
  defp read_last_alert_at do
    with {:ok, content} <- File.read(state_path()),
         {:ok, %{"last_alert_at" => last_alert_at}} when is_integer(last_alert_at) <-
           Jason.decode(content) do
      last_alert_at
    else
      _ -> nil
    end
  end

  @spec write_last_alert_at(integer() | nil) :: :ok
  defp write_last_alert_at(last_alert_at) do
    with :ok <- File.mkdir_p(Lolek.Cookies.state_dir()),
         :ok <- File.write(state_path(), Jason.encode!(%{last_alert_at: last_alert_at})) do
      :ok
    else
      {:error, reason} ->
        Logger.warning("Could not save the cookie alert state: #{inspect(reason)}")
    end
  end
end

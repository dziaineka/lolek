defmodule Lolek.Cookies do
  @moduledoc """
  Gives the cookies file for gallery-dl and yt-dlp, installs a cookies file that the
  admin sends, and reads the expiry dates of the login cookies.
  """

  require Logger

  @state_dir ".lolek"
  @uploaded_name "cookies.txt"
  @max_file_size 1_000_000
  # Python's cookie jar needs this first line.
  @magic_line "# Netscape HTTP Cookie File"
  @expiry_warning_days 7

  # The cookies that keep the login of each platform.
  @login_cookies [
    {:instagram, ["instagram.com"], ["sessionid"]},
    {:twitter, ["x.com", "twitter.com"], ["auth_token"]},
    {:youtube, ["youtube.com"], ["__Secure-3PSID", "SID"]},
    {:facebook, ["facebook.com"], ["c_user", "xs"]},
    {:tiktok, ["tiktok.com"], ["sessionid", "sid_tt"]}
  ]

  # A cleaned file keeps only the cookies of these sites. A browser export can have the
  # sessions of all sites, for example of a bank. google.com is not in the list: its
  # cookies give access to the whole Google account (Gmail, Drive), and yt-dlp signs in
  # to YouTube with the youtube.com cookies.
  @supported_domains ~w(instagram.com x.com twitter.com youtube.com facebook.com
                        tiktok.com threads.com threads.net bsky.app coub.com)

  @platform_names %{
    instagram: "Instagram",
    twitter: "X",
    youtube: "YouTube",
    facebook: "Facebook",
    tiktok: "TikTok"
  }

  @type tool :: :gallery_dl | :yt_dlp
  @type clean_result :: %{
          content: String.t(),
          logins: %{atom() => login_state()},
          kept: non_neg_integer(),
          removed: non_neg_integer()
        }
  @type install_result :: %{
          logins: %{atom() => login_state()},
          kept: non_neg_integer(),
          removed: non_neg_integer()
        }
  @type cookie :: %{domain: String.t(), name: String.t(), expires_at: non_neg_integer()}
  @type login_state ::
          {:ok, DateTime.t() | nil} | {:expires_soon, DateTime.t()} | {:expired, DateTime.t()}

  @doc """
  Returns the cookies file for the tool: the uploaded file or the configured file,
  whichever is newer. Returns nil when there is no file.
  """
  @spec path(tool()) :: String.t() | nil
  def path(tool) do
    configured = Application.fetch_env!(:lolek, config_key(tool))
    uploaded = uploaded_path()

    case {mtime(configured), mtime(uploaded)} do
      {_configured_mtime, nil} -> configured
      {nil, _uploaded_mtime} -> uploaded
      {configured_mtime, uploaded_mtime} when uploaded_mtime >= configured_mtime -> uploaded
      _newer_configured -> configured
    end
  end

  @doc "Returns the gallery-dl arguments that give the cookies file."
  @spec gallery_dl_args() :: [String.t()]
  def gallery_dl_args do
    case path(:gallery_dl) do
      nil -> []
      path -> ["--cookies", path]
    end
  end

  @doc """
  Returns the yt-dlp arguments that give the cookies file. yt-dlp writes to the file,
  so it gets a copy in the temporary directory. The copy is made again when the source
  file changes.
  """
  @spec yt_dlp_args() :: [String.t()]
  def yt_dlp_args do
    case path(:yt_dlp) do
      nil -> []
      source -> ["--cookies", writable_copy(source)]
    end
  end

  @doc """
  Tells `Lolek.CookieMonitor` about a failed run that used cookies. Returns the result
  without a change.
  """
  @spec report_failure(result, [String.t()], String.t()) :: result when result: term()
  def report_failure({:error, reason} = result, [_ | _] = _cookies_args, url) do
    Lolek.CookieMonitor.report_failure(url, reason)
    result
  end

  def report_failure(result, _cookies_args, _url), do: result

  @doc "Returns the path of the cookies file that the admin sent."
  @spec uploaded_path() :: String.t()
  def uploaded_path do
    Path.join(state_dir(), @uploaded_name)
  end

  @doc "Returns the folder for the state of Lolek. The file cleaner does not remove it."
  @spec state_dir() :: String.t()
  def state_dir do
    Path.join(Application.fetch_env!(:lolek, :download_path), @state_dir)
  end

  @doc "Returns the name of the state folder in the download folder."
  @spec state_dir_name() :: String.t()
  def state_dir_name, do: @state_dir

  @doc """
  Checks a cookies file in the Netscape format and keeps only the cookies of the
  supported sites. Returns the new file content, the login state of each platform, and
  the number of kept and removed cookies.
  """
  @spec clean(binary()) :: {:ok, clean_result()} | {:error, String.t()}
  def clean(content) when byte_size(content) > @max_file_size,
    do: {:error, "The file is too large (maximum #{div(@max_file_size, 1000)} KB)."}

  def clean(content) do
    with true <- String.valid?(content) || {:error, "The file is not a text file."},
         {lines, removed} = supported_lines(content),
         [_ | _] = cookies <- parse(Enum.join(lines, "\n")) do
      {:ok,
       %{
         content: Enum.join([@magic_line | lines], "\n") <> "\n",
         logins: login_states(cookies, DateTime.utc_now()),
         kept: length(cookies),
         removed: removed
       }}
    else
      [] -> {:error, "The file has no cookies of the supported sites in the Netscape format."}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Cleans a cookies file with `clean/1` and installs it as the uploaded cookies file.
  """
  @spec install(binary()) :: {:ok, install_result()} | {:error, String.t()}
  def install(content) do
    with {:ok, result} <- clean(content) do
      case write_file(uploaded_path(), result.content) do
        :ok -> {:ok, Map.delete(result, :content)}
        {:error, reason} -> {:error, "Could not save the file: #{inspect(reason)}"}
      end
    end
  end

  @doc """
  Writes a cookies file that only the owner can read. Another process never reads a
  partly written file.
  """
  @spec write_file(String.t(), String.t()) :: :ok | {:error, term()}
  def write_file(path, content), do: write_atomically(path, content)

  # Returns the cookie lines of the supported sites and the number of other cookies.
  @spec supported_lines(String.t()) :: {[String.t()], non_neg_integer()}
  defp supported_lines(content) do
    content
    |> String.split(["\r\n", "\n", "\r"])
    |> Enum.reduce({[], 0}, fn line, {lines, removed} ->
      case parse(line) do
        [%{domain: domain}] -> keep_supported(line, domain, {lines, removed})
        [] -> {lines, removed}
      end
    end)
    |> then(fn {lines, removed} -> {Enum.reverse(lines), removed} end)
  end

  @doc """
  Reads the login state of each platform from the cookies files in use. A platform
  without login cookies is not in the result.
  """
  @spec login_states(DateTime.t()) :: %{atom() => login_state()}
  def login_states(now) do
    [path(:gallery_dl), path(:yt_dlp)]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.flat_map(fn path ->
      case File.read(path) do
        {:ok, content} -> parse(content)
        {:error, _reason} -> []
      end
    end)
    |> login_states(now)
  end

  @doc """
  Describes the login state of each platform, one line for each platform, for
  example `"- Instagram: valid until 2027-06-28."`.
  """
  @spec login_lines(%{atom() => login_state()}) :: [String.t()]
  def login_lines(logins) do
    logins
    |> Enum.sort_by(fn {platform, _state} -> platform_name(platform) end)
    |> Enum.map(fn {platform, state} -> "- #{platform_name(platform)}: #{login_text(state)}" end)
  end

  @spec login_text(login_state()) :: String.t()
  defp login_text({:ok, nil}), do: "session cookie, no expiry date."
  defp login_text({:ok, at}), do: "valid until #{Date.to_string(at)}."
  defp login_text({:expires_soon, at}), do: "expires soon, on #{Date.to_string(at)}."

  defp login_text({:expired, at}),
    do: "EXPIRED on #{Date.to_string(at)}. Export the cookies again."

  @spec platform_name(atom()) :: String.t()
  defp platform_name(platform), do: Map.get(@platform_names, platform, to_string(platform))

  @doc "Reads the cookies of a file in the Netscape format. Other lines are ignored."
  @spec parse(String.t()) :: [cookie()]
  def parse(content) do
    content
    |> String.split("\n")
    |> Enum.flat_map(fn line ->
      case String.split(String.trim_trailing(line, "\r"), "\t") do
        [domain, _subdomains, _path, _secure, expires_at, name, _value]
        when domain != "" and name != "" ->
          cookie(domain, name, expires_at)

        _other ->
          []
      end
    end)
  end

  @spec cookie(String.t(), String.t(), String.t()) :: [cookie()]
  defp cookie(domain, name, expires_at) do
    case {domain, Integer.parse(expires_at)} do
      {"#HttpOnly_" <> domain, {expires_at, ""}} ->
        [%{domain: domain, name: name, expires_at: expires_at}]

      {"#" <> _comment, _expires_at} ->
        []

      {domain, {expires_at, ""}} ->
        [%{domain: domain, name: name, expires_at: expires_at}]

      _invalid ->
        []
    end
  end

  @spec keep_supported(String.t(), String.t(), {[String.t()], non_neg_integer()}) ::
          {[String.t()], non_neg_integer()}
  defp keep_supported(line, domain, {lines, removed}) do
    if domain_match?(domain, @supported_domains),
      do: {[line | lines], removed},
      else: {lines, removed + 1}
  end

  @spec login_states([cookie()], DateTime.t()) :: %{atom() => login_state()}
  defp login_states(cookies, now) do
    now_unix = DateTime.to_unix(now)
    warning_unix = now_unix + @expiry_warning_days * 24 * 60 * 60

    Enum.reduce(@login_cookies, %{}, fn {platform, domains, names}, states ->
      expiry_times =
        for %{domain: domain, name: name, expires_at: expires_at} <- cookies,
            name in names,
            domain_match?(domain, domains),
            do: expires_at

      case expiry_times do
        [] -> states
        _times -> Map.put(states, platform, login_state(expiry_times, now_unix, warning_unix))
      end
    end)
  end

  # A session cookie (expiry 0) does not expire at a known time.
  @spec login_state([non_neg_integer()], integer(), integer()) :: login_state()
  defp login_state(expiry_times, now_unix, warning_unix) do
    case expiry_times |> Enum.reject(&(&1 == 0)) |> Enum.min(fn -> nil end) do
      nil ->
        {:ok, nil}

      expires_at when expires_at <= now_unix ->
        {:expired, DateTime.from_unix!(expires_at)}

      expires_at when expires_at <= warning_unix ->
        {:expires_soon, DateTime.from_unix!(expires_at)}

      expires_at ->
        {:ok, DateTime.from_unix!(expires_at)}
    end
  end

  @spec domain_match?(String.t(), [String.t()]) :: boolean()
  defp domain_match?(domain, domains) do
    domain = domain |> String.trim_leading(".") |> String.downcase()
    Enum.any?(domains, &(domain == &1 or String.ends_with?(domain, "." <> &1)))
  end

  @spec writable_copy(String.t()) :: String.t()
  defp writable_copy(source) do
    writable = Path.join(System.tmp_dir!(), "yt_dlp_cookies.txt")
    key = {__MODULE__, :writable_copy}
    version = {source, mtime(source)}

    unless :persistent_term.get(key, nil) == version and File.exists?(writable) do
      case File.read(source) do
        {:ok, content} ->
          _ = write_atomically(writable, content)
          :persistent_term.put(key, version)

        {:error, reason} ->
          Logger.warning("Could not read the cookies file #{source}: #{inspect(reason)}")
      end
    end

    writable
  end

  @spec write_atomically(String.t(), String.t()) :: :ok | {:error, term()}
  defp write_atomically(path, content) do
    temporary_path = path <> ".tmp"

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(temporary_path, content),
         :ok <- File.chmod(temporary_path, 0o600) do
      File.rename(temporary_path, path)
    end
  after
    File.rm(path <> ".tmp")
  end

  @spec mtime(String.t() | nil) :: integer() | nil
  defp mtime(nil), do: nil

  defp mtime(path) do
    case File.stat(path, time: :posix) do
      {:ok, %File.Stat{mtime: mtime}} -> mtime
      {:error, _reason} -> nil
    end
  end

  @spec config_key(tool()) :: atom()
  defp config_key(:gallery_dl), do: :gallery_dl_cookies_file
  defp config_key(:yt_dlp), do: :yt_dlp_cookies_file
end

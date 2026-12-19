defmodule Lolek.ThreadsDownloader do
  @moduledoc """
  This module downloads public Threads videos through the web app HTTP endpoints.
  """

  require Logger

  @threads_hosts ["threads.com", "www.threads.com", "threads.net", "www.threads.net"]
  @threads_graphql_url "https://www.threads.com/api/graphql/"
  @threads_ua "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 " <>
                "(KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36"

  @shortcode_alphabet "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
  @permalink_query_name "BarcelonaPermalinkMobilePostColumnPageQuery"
  @permalink_query_doc_id "26667056749611275"

  @type token_bundle :: %{
          lsd: String.t(),
          csrf_token: String.t(),
          cookie_csrf_token: String.t() | nil,
          x_bloks_version_id: String.t() | nil,
          provider_variables: %{optional(String.t()) => boolean()}
        }

  @type http_response :: %{body: binary(), headers: [{binary(), binary()}], status: integer()}

  @type media_item :: %{url: String.t(), ext: String.t()}

  @spec download(String.t(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def download(url, output_file_path) do
    with {:ok, normalized_url} <- normalize_url(url),
         {:ok, html_response} <- get(normalized_url, html_headers()) do
      case fetch_media_url_from_page(html_response, normalized_url) do
        {:ok, media_url} -> download_media_file(media_url, output_file_path)
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @spec download_gallery(String.t(), String.t()) :: {:ok, [String.t()]} | {:error, String.t()}
  def download_gallery(url, output_dir) do
    with :ok <- File.mkdir_p(output_dir),
         {:ok, normalized_url} <- normalize_url(url),
         {:ok, html_response} <- get(normalized_url, html_headers()) do
      case fetch_media_items_from_page(html_response, normalized_url) do
        {:ok, [_ | _] = media_items} -> download_media_files(media_items, output_dir)
        {:error, reason} -> no_media_result(html_response, normalized_url, reason)
      end
    end
  end

  # A text-only post has no media. An empty list lets the downloader read the post text.
  @spec no_media_result(http_response(), String.t(), String.t()) ::
          {:ok, []} | {:error, String.t()}
  defp no_media_result(html_response, url, reason) do
    case text_post_from_page(html_response, url) do
      {:ok, _text} -> {:ok, []}
      {:error, _} -> {:error, reason}
    end
  end

  @doc """
  Reads the text of a Threads post without media.

  Returns an error when the post has media, so that the media downloaders can try it.
  """
  @spec fetch_text_post(String.t()) :: {:ok, String.t()} | {:error, term()}
  def fetch_text_post(url) do
    with {:ok, normalized_url} <- normalize_url(url),
         {:ok, html_response} <- get(normalized_url, html_headers()) do
      text_post_from_page(html_response, normalized_url)
    end
  end

  @spec text_post_from_page(http_response(), String.t()) :: {:ok, String.t()} | {:error, term()}
  def text_post_from_page(html_response, url) do
    with {:ok, shortcode} <- page_shortcode(html_response, url),
         %{} = node <-
           html_response.body
           |> extract_embedded_json()
           |> Lolek.Post.Threads.find_post(shortcode),
         [] <- do_collect_media(node),
         %Lolek.Post{text: text} when is_binary(text) <- Lolek.Post.Threads.parse(node, url),
         text when text != "" <- String.trim(text) do
      {:ok, text}
    else
      nil -> {:error, "Threads post data was not found"}
      [_ | _] -> {:error, :post_has_media}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :no_text_post}
    end
  end

  @spec caption(String.t()) :: {:ok, String.t() | nil} | {:error, String.t()}
  def caption(url) do
    with {:ok, normalized_url} <- normalize_url(url),
         {:ok, html_response} <- get(normalized_url, html_headers()) do
      case caption_from_page(html_response, normalized_url) do
        {:ok, caption} -> {:ok, caption}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @doc "Reads the post (author, text, counters, linked posts) from the Threads post page."
  @spec post(String.t()) :: {:ok, Lolek.Post.t()} | {:error, String.t()}
  def post(url) do
    with {:ok, normalized_url} <- normalize_url(url),
         {:ok, html_response} <- get(normalized_url, html_headers()) do
      post_from_page(html_response, normalized_url)
    end
  end

  @spec post_from_page(http_response(), String.t()) ::
          {:ok, Lolek.Post.t()} | {:error, String.t()}
  def post_from_page(html_response, url) do
    with {:ok, shortcode} <- page_shortcode(html_response, url),
         %{} = node <-
           html_response.body
           |> extract_embedded_json()
           |> Lolek.Post.Threads.find_post(shortcode) do
      {:ok, Lolek.Post.Threads.parse(node, url)}
    else
      nil -> {:error, "Threads post data was not found"}
      {:error, reason} -> {:error, reason}
    end
  end

  @spec normalize_url(String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def normalize_url(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host, path: path} = uri
      when scheme in ["http", "https"] and host in @threads_hosts and is_binary(path) ->
        normalized_path = String.replace(path, ~r|/media/?$|, "")

        normalized_uri = %URI{
          uri
          | scheme: "https",
            host: normalize_host(host),
            path: normalized_path,
            query: nil,
            fragment: nil
        }

        {:ok, URI.to_string(normalized_uri)}

      _ ->
        {:error, "Unsupported Threads URL"}
    end
  end

  @spec extract_shortcode(String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def extract_shortcode(url) do
    case URI.parse(url) do
      %URI{path: path} when is_binary(path) ->
        case Regex.run(~r|/(?:[^/]+/post\|share)/([A-Za-z0-9_-]+)|, path) do
          [_, shortcode] -> {:ok, shortcode}
          _ -> {:error, "Threads post shortcode not found"}
        end

      _ ->
        {:error, "Threads post shortcode not found"}
    end
  end

  @doc """
  Finds the shortcode of the post on the page. A share URL (`/share/<code>`) redirects
  to the post URL, and the share code is not the post code. The canonical link of the
  page gives the post URL.
  """
  @spec page_shortcode(http_response(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def page_shortcode(%{body: body}, url) do
    case Regex.run(~r/<link rel="canonical" href="([^"]+)"/, body) do
      [_, canonical_url] ->
        canonical_url
        |> String.replace("&#064;", "@")
        |> extract_shortcode()
        |> case do
          {:ok, shortcode} -> {:ok, shortcode}
          {:error, _} -> extract_shortcode(url)
        end

      _ ->
        extract_shortcode(url)
    end
  end

  @spec decode_shortcode(String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def decode_shortcode(shortcode) when is_binary(shortcode) and shortcode != "" do
    alphabet_index =
      @shortcode_alphabet
      |> String.graphemes()
      |> Enum.with_index()
      |> Map.new()

    shortcode
    |> String.graphemes()
    |> Enum.reduce_while(0, fn character, decoded ->
      case Map.fetch(alphabet_index, character) do
        {:ok, value} -> {:cont, decoded * 64 + value}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      :error -> {:error, "Invalid Threads shortcode"}
      decoded -> {:ok, Integer.to_string(decoded)}
    end
  end

  def decode_shortcode(_shortcode), do: {:error, "Invalid Threads shortcode"}

  @spec fetch_media_url_from_page(http_response(), String.t()) ::
          {:ok, String.t()} | {:error, String.t()}
  def fetch_media_url_from_page(html_response, url) do
    with {:ok, media_node} <- find_page_media(html_response, url) do
      case media_node do
        %{"video_versions" => [%{"url" => media_url} | _]} when is_binary(media_url) ->
          {:ok, media_url}

        _ ->
          {:error, "Threads video URL was not found"}
      end
    end
  end

  @spec fetch_media_items_from_page(http_response(), String.t()) ::
          {:ok, [media_item()]} | {:error, String.t()}
  def fetch_media_items_from_page(html_response, url) do
    with {:ok, media_node} <- find_page_media(html_response, url) do
      case do_collect_media(media_node) do
        [_ | _] = media_items -> {:ok, media_items}
        [] -> {:error, "Threads media items were not found"}
      end
    end
  end

  @spec caption_from_page(http_response(), String.t()) ::
          {:ok, String.t() | nil} | {:error, String.t()}
  def caption_from_page(html_response, url) do
    with {:ok, media_node} <- find_page_media(html_response, url) do
      {:ok, find_caption(media_node)}
    end
  end

  @spec extract_tokens(http_response()) :: {:ok, token_bundle()} | {:error, String.t()}
  def extract_tokens(%{body: body, headers: headers}) do
    with {:ok, lsd} <- extract_regex(body, ~r/"LSD",\[\],\{"token":"([^"]+)"/, "LSD token"),
         {:ok, csrf_token} <-
           extract_regex(
             body,
             ~r/InstagramSecurityConfig",\[\],\{"csrf_token":"([^"]+)"/,
             "CSRF token"
           ) do
      {:ok,
       %{
         lsd: lsd,
         csrf_token: csrf_token,
         cookie_csrf_token: extract_header_cookie(headers, "csrftoken"),
         x_bloks_version_id:
           extract_optional_regex(body, ~r/WebBloksVersioningID",\[\],\{"versioningID":"([^"]+)"/),
         provider_variables: extract_provider_variables(body)
       }}
    end
  end

  @spec find_page_media(http_response(), String.t()) :: {:ok, map()} | {:error, String.t()}
  defp find_page_media(html_response, url) do
    media_nodes =
      html_response.body
      |> extract_embedded_json()
      |> Enum.flat_map(&collect_media_nodes/1)

    media_node =
      case page_shortcode(html_response, url) do
        {:ok, shortcode} ->
          Enum.find(media_nodes, &(Map.get(&1, "code") == shortcode)) || List.first(media_nodes)

        _ ->
          List.first(media_nodes)
      end

    case media_node do
      nil -> {:error, "Threads media data was not found"}
      media_node -> {:ok, media_node}
    end
  end

  @spec extract_embedded_json(String.t()) :: [term()]
  defp extract_embedded_json(body) do
    json_script_regex =
      Regex.compile!("<script type=\"application/json\"[^>]*>(.*?)</script>", "s")

    json_script_regex
    |> Regex.scan(body, capture: :all_but_first)
    |> Enum.flat_map(fn [json] ->
      case Jason.decode(json) do
        {:ok, term} -> [term]
        {:error, _} -> []
      end
    end)
  end

  @spec collect_media_nodes(term()) :: [map()]
  defp collect_media_nodes(%{"video_versions" => _} = media_node), do: [media_node]
  defp collect_media_nodes(%{"image_versions2" => _} = media_node), do: [media_node]
  defp collect_media_nodes(%{"carousel_media" => _} = media_node), do: [media_node]

  defp collect_media_nodes(%{} = map) do
    Enum.flat_map(Map.values(map), &collect_media_nodes/1)
  end

  defp collect_media_nodes(list) when is_list(list) do
    Enum.flat_map(list, &collect_media_nodes/1)
  end

  defp collect_media_nodes(_), do: []

  @spec graphql_requests(String.t(), String.t(), token_bundle()) :: [map()]
  def graphql_requests(url, post_id, tokens) do
    referer = url
    permalink_variables = Map.put(tokens.provider_variables, "postID", post_id)

    [
      %{
        name: @permalink_query_name,
        doc_id: @permalink_query_doc_id,
        endpoint: @threads_graphql_url,
        variables: permalink_variables,
        headers: graphql_headers(tokens, referer, @permalink_query_name)
      },
      %{
        name: @permalink_query_name,
        doc_id: @permalink_query_doc_id,
        endpoint: @threads_graphql_url,
        variables: permalink_variables,
        headers: graphql_headers(tokens, media_route_url(referer), @permalink_query_name)
      }
    ]
  end

  @spec fetch_media_url([String.t()], String.t(), token_bundle()) ::
          {:ok, String.t()} | {:error, String.t()}
  def fetch_media_url(urls, post_id, tokens) do
    urls
    |> Enum.uniq()
    |> Enum.flat_map(&graphql_requests(&1, post_id, tokens))
    |> Enum.reduce_while({:error, "Threads video URL was not found"}, fn request, _acc ->
      handle_graphql_request(request, tokens)
    end)
  end

  @spec handle_graphql_request(map(), token_bundle()) ::
          {:halt, {:ok, String.t()}} | {:cont, {:error, String.t()}}
  defp handle_graphql_request(request, tokens) do
    case execute_graphql_request(request, tokens) do
      {:ok, response} ->
        case extract_media_url(response.body) do
          {:ok, media_url} -> {:halt, {:ok, media_url}}
          {:error, _} -> {:cont, {:error, "Threads video URL was not found"}}
        end

      {:error, reason} ->
        Logger.warning("Threads GraphQL request failed: #{reason}")
        {:cont, {:error, "Threads video URL was not found"}}
    end
  end

  @spec do_collect_media(term()) :: [media_item()]
  defp do_collect_media(%{"carousel_media" => items}) when is_list(items) do
    Enum.flat_map(items, &do_collect_media/1)
  end

  defp do_collect_media(%{"video_versions" => [%{"url" => url} | _]}) when is_binary(url) do
    [%{url: decode_json_escaped_url(url), ext: ".mp4"}]
  end

  defp do_collect_media(%{"image_versions2" => %{"candidates" => [%{"url" => url} | _]}})
       when is_binary(url) do
    [%{url: decode_json_escaped_url(url), ext: ".jpg"}]
  end

  defp do_collect_media(%{} = map) do
    Enum.flat_map(Map.values(map), &do_collect_media/1)
  end

  defp do_collect_media(list) when is_list(list) do
    Enum.flat_map(list, &do_collect_media/1)
  end

  defp do_collect_media(_), do: []

  @spec download_media_files([media_item()], String.t()) ::
          {:ok, [String.t()]} | {:error, String.t()}
  defp download_media_files(media_items, output_dir) do
    media_items
    |> Lolek.StreamDownload.download_each(fn {%{url: url}, index} ->
      download_media_file(url, Path.join(output_dir, String.pad_leading("#{index}", 3, "0")))
    end)
    |> case do
      {:error, :processing_deadline_exceeded} -> {:error, "processing deadline exceeded"}
      result -> result
    end
  end

  @spec extract_media_url(String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def extract_media_url(body) do
    patterns = [
      ~r/"video_versions"\s*:\s*\[\{[^\]]*?"url"\s*:\s*"([^"]+)"/s,
      ~r/"video_url"\s*:\s*"([^"]+)"/,
      ~r/"dash_manifest"\s*:\s*"([^"]+)"/,
      ~r/"downloadable_uri"\s*:\s*"([^"]+)"/
    ]

    case Enum.find_value(patterns, fn pattern -> extract_optional_regex(body, pattern) end) do
      nil -> {:error, "Threads video URL was not found"}
      encoded_url -> {:ok, decode_json_escaped_url(encoded_url)}
    end
  end

  @spec extract_all_media_items(String.t()) :: {:ok, [media_item()]} | {:error, String.t()}
  def extract_all_media_items(body) do
    case Jason.decode(body) do
      {:ok, json} -> {:ok, do_collect_media(json)}
      {:error, reason} -> {:error, "Failed to parse Threads response: #{inspect(reason)}"}
    end
  end

  @spec extract_caption(String.t()) :: {:ok, String.t() | nil} | {:error, String.t()}
  def extract_caption(body) do
    case Jason.decode(body) do
      {:ok, json} -> {:ok, find_caption(json)}
      {:error, reason} -> {:error, reason}
    end
  end

  @spec execute_graphql_request(map(), token_bundle()) ::
          {:ok, http_response()} | {:error, String.t()}
  defp execute_graphql_request(request, tokens) do
    body =
      URI.encode_query(%{
        "fb_api_caller_class" => "RelayModern",
        "fb_api_req_friendly_name" => request.name,
        "server_timestamps" => "true",
        "doc_id" => request.doc_id,
        "variables" => Jason.encode!(request.variables),
        "lsd" => tokens.lsd
      })

    with {:ok, response} <- curl_post(request.endpoint, body, request.headers),
         :ok <- validate_graphql_response(response.body) do
      {:ok, response}
    end
  end

  @spec curl_post(String.t(), String.t(), [{String.t(), String.t()}]) ::
          {:ok, http_response()} | {:error, String.t()}
  defp curl_post(url, body, headers) do
    args =
      [
        "-sS",
        "--http1.1",
        "-X",
        "POST",
        url,
        "--data-binary",
        body,
        "-w",
        "\n__CURL_STATUS__:%{http_code}"
      ] ++
        Enum.flat_map(headers, fn {name, value} -> ["-H", "#{name}: #{value}"] end)

    case Lolek.Command.run("curl", args,
           timeout: command_timeout(:download_command_timeout_seconds)
         ) do
      {:ok, result} ->
        response = result |> Keyword.get(:stdout, []) |> IO.iodata_to_binary()
        parse_curl_response(response)

      {:error, error} ->
        {:error, "curl POST failed: #{inspect(error)}"}
    end
  end

  @spec command_timeout(atom()) :: pos_integer()
  defp command_timeout(config_key) do
    :lolek
    |> Application.fetch_env!(config_key)
    |> :timer.seconds()
  end

  @spec parse_curl_response(String.t()) :: {:ok, http_response()} | {:error, String.t()}
  defp parse_curl_response(response) do
    marker = "\n__CURL_STATUS__:"

    case String.split(response, marker, parts: 2) do
      [body, status] ->
        case Integer.parse(String.trim(status)) do
          {http_status, ""} when http_status in 200..299 ->
            {:ok, %{status: http_status, body: body, headers: []}}

          {http_status, ""} ->
            {:error, "HTTP POST failed with status #{http_status}"}

          _ ->
            {:error, "curl response status could not be parsed"}
        end

      _ ->
        {:error, "curl response status marker was not found"}
    end
  end

  @spec download_media_file(String.t(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  defp download_media_file(media_url, output_file_path) do
    Lolek.StreamDownload.download(media_url, output_file_path, download_headers())
  end

  @spec get(String.t(), [{String.t(), String.t()}]) ::
          {:ok, http_response()} | {:error, String.t()}
  defp get(url, headers) do
    Lolek.PageCache.fetch({__MODULE__, url, headers}, fn -> fetch_page(url, headers) end)
  end

  @spec fetch_page(String.t(), [{String.t(), String.t()}]) ::
          {:ok, http_response()} | {:error, String.t()}
  defp fetch_page(url, headers) do
    all_headers = [{"user-agent", @threads_ua} | headers]

    case Req.get(url, headers: all_headers, max_redirects: 5) do
      {:ok, %Req.Response{status: status, body: body, headers: response_headers}}
      when status in 200..299 ->
        headers_list =
          Enum.flat_map(response_headers, fn {name, values} ->
            Enum.map(values, &{name, &1})
          end)

        {:ok, %{status: status, body: to_string(body), headers: headers_list}}

      {:ok, %Req.Response{status: status}} ->
        {:error, "HTTP GET failed with status #{status}"}

      {:error, exception} ->
        {:error, format_error(exception)}
    end
  end

  @spec normalize_host(String.t()) :: String.t()
  defp normalize_host(host) when host in ["threads.net", "www.threads.net"], do: "www.threads.com"
  defp normalize_host(host), do: host

  @spec html_headers() :: [{String.t(), String.t()}]
  defp html_headers do
    [
      {"accept", "text/html,application/xhtml+xml"},
      {"accept-language", "en-US,en;q=0.9"},
      {"sec-fetch-site", "none"},
      {"sec-fetch-mode", "navigate"},
      {"sec-fetch-dest", "document"}
    ]
  end

  @spec download_headers() :: [{String.t(), String.t()}]
  defp download_headers do
    [
      {"user-agent", @threads_ua},
      {"accept", "*/*"},
      {"accept-language", "en-US,en;q=0.9"}
    ]
  end

  @spec graphql_headers(token_bundle(), String.t(), String.t()) ::
          [{String.t(), String.t()}]
  defp graphql_headers(tokens, referer, query_name) do
    headers = [
      {"accept", "*/*"},
      {"content-type", "application/x-www-form-urlencoded"},
      {"origin", "https://www.threads.com"},
      {"referer", referer},
      {"accept-language", "en-US,en;q=0.9"},
      {"x-csrftoken", tokens.csrf_token},
      {"x-fb-friendly-name", query_name},
      {"x-ig-app-id", "238260118697367"}
    ]

    headers =
      case tokens.cookie_csrf_token do
        nil -> headers
        cookie_csrf_token -> [{"cookie", "csrftoken=#{cookie_csrf_token}"} | headers]
      end

    case tokens.x_bloks_version_id do
      nil -> headers
      version_id -> [{"x-bloks-version-id", version_id} | headers]
    end
  end

  @spec extract_provider_variables(String.t()) :: %{optional(String.t()) => boolean()}
  defp extract_provider_variables(body) do
    %{
      "__relay_internal__pv__BarcelonaCanSeeSponsoredContentrelayprovider" => false,
      "__relay_internal__pv__BarcelonaHasCommunitiesrelayprovider" => extract_gkx(body, "6542"),
      "__relay_internal__pv__BarcelonaHasCommunityEntityCardrelayprovider" =>
        extract_gkx(body, "23446"),
      "__relay_internal__pv__BarcelonaHasCommunityTopContributorsrelayprovider" =>
        extract_gkx(body, "17942"),
      "__relay_internal__pv__BarcelonaHasDearAlgoConsumptionrelayprovider" =>
        extract_gkx(body, "4511"),
      "__relay_internal__pv__BarcelonaHasDearAlgoWebProductionrelayprovider" =>
        extract_gkx(body, "14866"),
      "__relay_internal__pv__BarcelonaHasEventBadgerelayprovider" => extract_gkx(body, "3960"),
      "__relay_internal__pv__BarcelonaHasGameScoreSharerelayprovider" =>
        extract_gkx(body, "18268"),
      "__relay_internal__pv__BarcelonaHasGhostPostEmojiActivationrelayprovider" =>
        extract_gkx(body, "1636"),
      "__relay_internal__pv__BarcelonaHasInlineReplyComposerrelayprovider" =>
        extract_qex(body, "1013"),
      "__relay_internal__pv__BarcelonaHasMessagingrelayprovider" => extract_qex(body, "552"),
      "__relay_internal__pv__BarcelonaHasMusicrelayprovider" => extract_gkx(body, "10317"),
      "__relay_internal__pv__BarcelonaHasNewspaperLinkStylerelayprovider" =>
        extract_gkx(body, "15632"),
      "__relay_internal__pv__BarcelonaHasPublicViewCountCardrelayprovider" =>
        extract_gkx(body, "21940"),
      "__relay_internal__pv__BarcelonaHasScorecardCommunityrelayprovider" =>
        extract_gkx(body, "22721"),
      "__relay_internal__pv__BarcelonaIsCrawlerrelayprovider" => extract_gkx(body, "22947"),
      "__relay_internal__pv__BarcelonaIsInternalUserrelayprovider" => extract_gkx(body, "8271"),
      "__relay_internal__pv__BarcelonaIsLoggedInrelayprovider" => extract_gkx(body, "7479"),
      "__relay_internal__pv__BarcelonaIsSearchDiscoveryEnabledrelayprovider" =>
        extract_gkx(body, "10813"),
      "__relay_internal__pv__BarcelonaOptionalCookiesEnabledrelayprovider" =>
        extract_gkx(body, "8583"),
      "__relay_internal__pv__BarcelonaShouldShowFediverseM075Featuresrelayprovider" =>
        extract_meta_config(body, "92")
    }
  end

  @spec extract_gkx(String.t(), String.t()) :: boolean()
  defp extract_gkx(body, id) do
    String.contains?(body, ~s("#{id}":{"result":true))
  end

  @spec extract_qex(String.t(), String.t()) :: boolean()
  defp extract_qex(body, id) do
    String.contains?(body, ~s("#{id}":{"r":true))
  end

  @spec extract_meta_config(String.t(), String.t()) :: boolean()
  defp extract_meta_config(body, id) do
    String.contains?(body, ~s("#{id}":{"value":true))
  end

  @spec extract_regex(String.t(), Regex.t(), String.t()) ::
          {:ok, String.t()} | {:error, String.t()}
  defp extract_regex(body, regex, label) do
    case Regex.run(regex, body) do
      [_, value] -> {:ok, value}
      _ -> {:error, "Threads #{label} was not found"}
    end
  end

  @spec extract_optional_regex(String.t(), Regex.t()) :: String.t() | nil
  defp extract_optional_regex(body, regex) do
    case Regex.run(regex, body) do
      [_, value] -> value
      _ -> nil
    end
  end

  @spec find_caption(term()) :: String.t() | nil
  defp find_caption(%{} = map) do
    caption_from_map(map) || Enum.find_value(Map.values(map), &find_caption/1)
  end

  defp find_caption(values) when is_list(values), do: Enum.find_value(values, &find_caption/1)
  defp find_caption(_value), do: nil

  @spec caption_from_map(map()) :: String.t() | nil
  defp caption_from_map(%{"caption" => %{"text" => text}}) when is_binary(text) and text != "",
    do: text

  defp caption_from_map(%{"caption" => text}) when is_binary(text) and text != "", do: text

  defp caption_from_map(%{
         "text_post_app_info" => %{"text_fragments" => %{"fragments" => fragments}}
       })
       when is_list(fragments) do
    fragments
    |> Enum.map_join(&fragment_text/1)
    |> String.trim()
    |> case do
      "" -> nil
      text -> text
    end
  end

  defp caption_from_map(_map), do: nil

  @spec fragment_text(term()) :: String.t()
  defp fragment_text(%{"plaintext" => text}) when is_binary(text), do: text
  defp fragment_text(%{"text" => text}) when is_binary(text), do: text
  defp fragment_text(text) when is_binary(text), do: text
  defp fragment_text(_fragment), do: ""

  @spec extract_header_cookie([{binary(), binary()}], String.t()) :: String.t() | nil
  defp extract_header_cookie(headers, cookie_name) do
    Enum.find_value(headers, &header_cookie_value(&1, cookie_name))
  end

  @spec header_cookie_value({binary(), binary()}, String.t()) :: String.t() | nil
  defp header_cookie_value({header_name, value}, cookie_name) do
    if String.downcase(header_name) == "set-cookie" do
      case Regex.run(~r/#{cookie_name}=([^;]+)/, value) do
        [_, cookie_value] -> cookie_value
        _ -> nil
      end
    end
  end

  @spec decode_json_escaped_url(String.t()) :: String.t()
  defp decode_json_escaped_url(encoded_url) do
    encoded_url
    |> String.replace("\\/", "/")
    |> String.replace("&amp;", "&")
    |> URI.decode()
  end

  @spec media_route_url(String.t()) :: String.t()
  defp media_route_url(url) do
    uri = URI.parse(url)
    path = uri.path |> String.trim_trailing("/") |> Kernel.<>("/media")
    URI.to_string(%URI{uri | path: path})
  end

  @spec format_error(term()) :: String.t()
  defp format_error(reason) when is_exception(reason), do: Exception.message(reason)
  defp format_error(reason), do: inspect(reason)

  @spec validate_graphql_response(String.t()) :: :ok | {:error, String.t()}
  defp validate_graphql_response(body) do
    cond do
      String.starts_with?(body, "<!DOCTYPE html>") ->
        {:error, "Threads returned HTML instead of GraphQL JSON"}

      String.contains?(body, "missing_required_variable_value") ->
        {:error, "Threads GraphQL request is missing required variables"}

      String.contains?(body, "\"errors\"") and not String.contains?(body, "\"video_versions\"") ->
        {:error, "Threads GraphQL returned errors"}

      true ->
        :ok
    end
  end
end

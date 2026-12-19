defmodule Lolek.PageCache do
  @moduledoc """
  Keeps the pages that one request fetched, so that the request fetches each page one
  time. The pages are kept in the process of the request, only in `scope/1`.
  """

  @key {__MODULE__, :pages}

  @doc "Runs `fun` with an empty page cache. The cache is removed after `fun`."
  @spec scope((-> result)) :: result when result: term()
  def scope(fun) when is_function(fun, 0) do
    previous = Process.put(@key, %{})

    try do
      fun.()
    after
      if previous, do: Process.put(@key, previous), else: Process.delete(@key)
    end
  end

  @doc """
  Returns the cached page of `key`, or runs `fetch_fun` and caches a successful result.
  Outside `scope/1`, it always runs `fetch_fun`.
  """
  @spec fetch(term(), (-> {:ok, page} | {:error, reason})) :: {:ok, page} | {:error, reason}
        when page: term(), reason: term()
  def fetch(key, fetch_fun) when is_function(fetch_fun, 0) do
    case Process.get(@key) do
      nil ->
        fetch_fun.()

      %{^key => page} ->
        {:ok, page}

      pages ->
        with {:ok, page} <- fetch_fun.() do
          Process.put(@key, Map.put(pages, key, page))
          {:ok, page}
        end
    end
  end
end

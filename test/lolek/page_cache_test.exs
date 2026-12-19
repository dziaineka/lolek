defmodule Lolek.PageCacheTest do
  use ExUnit.Case, async: true

  test "fetches each page one time in a scope" do
    counter = :counters.new(1, [])

    fetch = fn ->
      :counters.add(counter, 1, 1)
      {:ok, "page"}
    end

    assert {{:ok, "page"}, {:ok, "page"}, {:ok, "other"}} =
             Lolek.PageCache.scope(fn ->
               {Lolek.PageCache.fetch(:url, fetch), Lolek.PageCache.fetch(:url, fetch),
                Lolek.PageCache.fetch(:other_url, fn -> {:ok, "other"} end)}
             end)

    assert :counters.get(counter, 1) == 1
  end

  test "does not cache errors" do
    counter = :counters.new(1, [])

    fetch = fn ->
      :counters.add(counter, 1, 1)
      {:error, :failed}
    end

    Lolek.PageCache.scope(fn ->
      assert {:error, :failed} = Lolek.PageCache.fetch(:url, fetch)
      assert {:error, :failed} = Lolek.PageCache.fetch(:url, fetch)
    end)

    assert :counters.get(counter, 1) == 2
  end

  test "fetches again outside a scope and after the scope" do
    counter = :counters.new(1, [])

    fetch = fn ->
      :counters.add(counter, 1, 1)
      {:ok, "page"}
    end

    Lolek.PageCache.fetch(:url, fetch)
    Lolek.PageCache.fetch(:url, fetch)
    Lolek.PageCache.scope(fn -> Lolek.PageCache.fetch(:url, fetch) end)
    Lolek.PageCache.scope(fn -> Lolek.PageCache.fetch(:url, fetch) end)

    assert :counters.get(counter, 1) == 4
  end
end

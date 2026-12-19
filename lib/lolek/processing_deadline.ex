defmodule Lolek.ProcessingDeadline do
  @moduledoc """
  Enforces one monotonic deadline across all stages of a media request.
  """

  @deadline_key {__MODULE__, :deadline}
  @command_state_key {__MODULE__, :command_state}
  @cancel_message {__MODULE__, :cancel}
  # The time that parallel workers get to stop their commands: the default command
  # kill timeout (5 s), 1 s for erlexec, and 2 s more.
  @parallel_cleanup_timeout :timer.seconds(8)

  @type deadline_error :: {:error, :processing_deadline_exceeded}

  @doc "Runs work within the timeout and cleans up any active command before returning."
  @spec run((-> term()), non_neg_integer()) :: term() | deadline_error()
  def run(_fun, timeout) when timeout <= 0, do: {:error, :processing_deadline_exceeded}

  def run(fun, timeout) when is_function(fun, 0) do
    # The atomic holds the time that the work needs to stop its commands after a
    # cancellation. parallel_map/3 sets it for all of its commands.
    command_state = :atomics.new(1, [])

    task =
      Task.async(fn ->
        Process.put(@deadline_key, System.monotonic_time(:millisecond) + timeout)
        Process.put(@command_state_key, command_state)
        fun.()
      end)

    case Task.yield(task, timeout) do
      {:ok, result} ->
        result

      {:exit, reason} ->
        exit(reason)

      nil ->
        stop_task(task, :atomics.get(command_state, 1))

        {:error, :processing_deadline_exceeded}
    end
  end

  @doc false
  @spec with_command(non_neg_integer(), (-> result)) :: result when result: term()
  def with_command(kill_timeout, fun) when is_function(fun, 0) do
    case Process.get(@command_state_key) do
      nil ->
        fun.()

      command_state ->
        # erlexec gets 1s to reap pid. Grant additional 1s here.
        :atomics.put(command_state, 1, :timer.seconds(kill_timeout + 2))

        try do
          fun.()
        after
          :atomics.put(command_state, 1, 0)
        end
    end
  end

  @doc """
  Runs `fun` for each item in parallel processes, with a maximum of `max_concurrency`
  processes at one time. Returns the results in the order of the items.

  The processes use the active deadline. When the deadline stops the work, the
  processes stop their commands, and each item that did not complete gives
  `{:error, :processing_deadline_exceeded}`.
  """
  @spec parallel_map([item], (item -> result), pos_integer()) :: [result | deadline_error()]
        when item: term(), result: term()
  def parallel_map(items, fun, max_concurrency)
      when is_function(fun, 1) and is_integer(max_concurrency) and max_concurrency > 0 do
    deadline = Process.get(@deadline_key)
    logger_metadata = Logger.metadata()

    worker = fn item ->
      if deadline, do: Process.put(@deadline_key, deadline)
      Logger.metadata(logger_metadata)
      fun.(item)
    end

    with_parallel_cleanup(fn ->
      items
      |> Enum.with_index()
      |> collect_parallel(%{}, %{}, worker, max_concurrency)
    end)
  end

  # Each worker can have a command that must stop. They stop at the same time.
  @spec with_parallel_cleanup((-> result)) :: result when result: term()
  defp with_parallel_cleanup(fun) do
    case Process.get(@command_state_key) do
      nil ->
        fun.()

      command_state ->
        :atomics.put(command_state, 1, @parallel_cleanup_timeout)

        try do
          fun.()
        after
          :atomics.put(command_state, 1, 0)
        end
    end
  end

  @spec collect_parallel(
          [{term(), non_neg_integer()}],
          %{reference() => {Task.t(), non_neg_integer()}},
          %{non_neg_integer() => term()},
          (term() -> term()),
          pos_integer()
        ) :: [term()]
  defp collect_parallel([{item, index} | pending], running, results, worker, max_concurrency)
       when map_size(running) < max_concurrency do
    task = Task.async(fn -> worker.(item) end)
    running = Map.put(running, task.ref, {task, index})
    collect_parallel(pending, running, results, worker, max_concurrency)
  end

  defp collect_parallel([], running, results, _worker, _max_concurrency)
       when map_size(running) == 0 do
    results |> Enum.sort() |> Enum.map(fn {_index, result} -> result end)
  end

  defp collect_parallel(pending, running, results, worker, max_concurrency) do
    receive do
      {ref, result} when is_map_key(running, ref) ->
        Process.demonitor(ref, [:flush])
        {{_task, index}, running} = Map.pop(running, ref)
        results = Map.put(results, index, result)
        collect_parallel(pending, running, results, worker, max_concurrency)

      @cancel_message ->
        cancel_parallel(running)

        pending
        |> Enum.concat(Enum.map(Map.values(running), fn {_task, index} -> {nil, index} end))
        |> Enum.reduce(results, fn {_item, index}, results ->
          Map.put(results, index, {:error, :processing_deadline_exceeded})
        end)
        |> Enum.sort()
        |> Enum.map(fn {_index, result} -> result end)
    end
  end

  @spec cancel_parallel(%{reference() => {Task.t(), non_neg_integer()}}) :: :ok
  defp cancel_parallel(running) do
    tasks = Enum.map(Map.values(running), fn {task, _index} -> task end)
    Enum.each(tasks, &send(&1.pid, @cancel_message))

    tasks
    |> Task.yield_many(@parallel_cleanup_timeout)
    |> Enum.each(fn
      {task, nil} -> Task.shutdown(task, :brutal_kill)
      _completed -> :ok
    end)
  end

  @doc false
  @spec cancellation_message() :: term()
  def cancellation_message, do: @cancel_message

  @doc "Returns a command timeout capped by the active processing deadline."
  @spec limit_timeout(timeout()) :: timeout()
  def limit_timeout(timeout) do
    case Process.get(@deadline_key) do
      nil -> timeout
      deadline -> min_timeout(timeout, remaining_timeout(deadline))
    end
  end

  @doc "Returns whether the active processing deadline has elapsed."
  @spec expired?() :: boolean()
  def expired? do
    case Process.get(@deadline_key) do
      nil -> false
      deadline -> remaining_timeout(deadline) == 0
    end
  end

  @spec stop_task(Task.t(), non_neg_integer()) :: :ok
  defp stop_task(task, cleanup_timeout) when cleanup_timeout > 0 do
    # Let it stop the pid before we murder the worker.
    send(task.pid, @cancel_message)

    if Task.yield(task, cleanup_timeout) == nil do
      Task.shutdown(task, :brutal_kill)
    end

    :ok
  end

  defp stop_task(task, 0) do
    # Last resort. :(
    # Some lingering resources can be left behind, e.g. local upload files. SAD.
    Task.shutdown(task, :brutal_kill)
    :ok
  end

  @spec min_timeout(timeout(), non_neg_integer()) :: non_neg_integer()
  defp min_timeout(:infinity, remaining), do: remaining
  defp min_timeout(timeout, remaining), do: min(timeout, remaining)

  @spec remaining_timeout(integer()) :: non_neg_integer()
  defp remaining_timeout(deadline) do
    max(deadline - System.monotonic_time(:millisecond), 0)
  end
end

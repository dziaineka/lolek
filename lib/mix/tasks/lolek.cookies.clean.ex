defmodule Mix.Tasks.Lolek.Cookies.Clean do
  @shortdoc "Keeps only the cookies of the sites that Lolek supports"

  @moduledoc """
  Removes the cookies of other sites from a cookies file (Netscape format), so that
  you can send the file to the bot without your other sessions.

      mix lolek.cookies.clean INPUT [OUTPUT]

  The default OUTPUT is `INPUT` with the `.lolek.txt` extension, for example
  `cookies.txt` gives `cookies.lolek.txt`. The task does not overwrite INPUT. Only
  the owner can read OUTPUT. The task shows the number of cookies and the logins in
  the file, but not the cookie values.
  """

  use Mix.Task

  @impl Mix.Task
  @spec run([String.t()]) :: :ok
  def run(args) do
    {input, output} = paths(args)

    content =
      case File.read(input) do
        {:ok, content} -> content
        {:error, reason} -> Mix.raise("Could not read #{input}: #{:file.format_error(reason)}")
      end

    result =
      case Lolek.Cookies.clean(content) do
        {:ok, result} -> result
        {:error, reason} -> Mix.raise(reason)
      end

    case Lolek.Cookies.write_file(output, result.content) do
      :ok -> :ok
      {:error, reason} -> Mix.raise("Could not write #{output}: #{inspect(reason)}")
    end

    Mix.shell().info(report(output, result))
  end

  @spec paths([String.t()]) :: {String.t(), String.t()}
  defp paths([input]), do: {input, default_output(input)}

  defp paths([input, output]) do
    if Path.expand(input) == Path.expand(output),
      do:
        Mix.raise("OUTPUT must not be INPUT. Keep the original file until you check the result.")

    {input, output}
  end

  defp paths(_args), do: Mix.raise("Usage: mix lolek.cookies.clean INPUT [OUTPUT]")

  @spec default_output(String.t()) :: String.t()
  defp default_output(input) do
    Path.join(Path.dirname(input), Path.basename(input, Path.extname(input)) <> ".lolek.txt")
  end

  @spec report(String.t(), Lolek.Cookies.clean_result()) :: String.t()
  defp report(output, %{kept: kept, removed: removed, logins: logins}) do
    login_lines =
      case Lolek.Cookies.login_lines(logins) do
        [] -> ["No login cookies of Instagram, X, YouTube, Facebook, or TikTok are in the file."]
        lines -> ["Logins in the file:" | lines]
      end

    Enum.join(
      [
        "Wrote #{output}: kept #{kept} cookies of the supported sites, " <>
          "removed #{removed} cookies of other sites."
        | login_lines
      ],
      "\n"
    )
  end
end

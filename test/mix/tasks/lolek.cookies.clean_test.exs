defmodule Mix.Tasks.Lolek.Cookies.CleanTest do
  use ExUnit.Case

  import Lolek.Test.AdminTelegram, only: [cookie_line: 3]

  @moduletag :tmp_dir

  setup do
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(Mix.Shell.IO) end)
  end

  test "writes only the cookies of the supported sites", %{tmp_dir: tmp_dir} do
    input = Path.join(tmp_dir, "cookies.txt")
    future = System.os_time(:second) + 100 * 24 * 60 * 60

    File.write!(
      input,
      Enum.join(
        [
          "# Netscape HTTP Cookie File",
          cookie_line(".instagram.com", "sessionid", future),
          cookie_line(".bank.example", "session", future)
        ],
        "\n"
      )
    )

    Mix.Tasks.Lolek.Cookies.Clean.run([input])

    output = Path.join(tmp_dir, "cookies.lolek.txt")
    assert File.read!(output) =~ "instagram.com"
    refute File.read!(output) =~ "bank.example"
    assert File.read!(input) =~ "bank.example"
    assert File.stat!(output).mode |> Bitwise.band(0o777) == 0o600

    assert_received {:mix_shell, :info, [report]}
    assert report =~ "kept 1 cookies"
    assert report =~ "removed 1 cookies"
    assert report =~ ~r/- Instagram: valid until \d{4}-\d{2}-\d{2}\./
    refute report =~ "secret-value"
  end

  test "writes to the given output and does not overwrite the input", %{tmp_dir: tmp_dir} do
    input = Path.join(tmp_dir, "cookies.txt")
    output = Path.join(tmp_dir, "clean.txt")
    File.write!(input, cookie_line(".x.com", "auth_token", 0))

    Mix.Tasks.Lolek.Cookies.Clean.run([input, output])
    assert File.read!(output) =~ "auth_token"

    assert_raise Mix.Error, ~r/OUTPUT must not be INPUT/, fn ->
      Mix.Tasks.Lolek.Cookies.Clean.run([input, input])
    end
  end

  test "stops with an error for a file without supported cookies", %{tmp_dir: tmp_dir} do
    input = Path.join(tmp_dir, "cookies.txt")
    File.write!(input, cookie_line(".bank.example", "session", 0))

    assert_raise Mix.Error, ~r/no cookies of the supported sites/, fn ->
      Mix.Tasks.Lolek.Cookies.Clean.run([input])
    end

    refute File.exists?(Path.join(tmp_dir, "cookies.lolek.txt"))
  end
end

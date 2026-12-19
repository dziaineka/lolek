defmodule Lolek.CookieMonitorTest do
  use ExUnit.Case

  import Lolek.Test.AdminTelegram, only: [cookie_line: 3]

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    Lolek.Test.AdminTelegram.setup_env(tmp_dir)
  end

  describe "auth_error?/1" do
    test "finds rejected logins in the tool output" do
      assert Lolek.CookieMonitor.auth_error?(
               {:gallery_dl,
                [
                  stderr: [
                    "[instagram][error] HttpError: '401 Unauthorized' for 'https://www.instagram.com/api/v1/media/1/info/'\n"
                  ],
                  exit_status: 4
                ]}
             )

      assert Lolek.CookieMonitor.auth_error?(
               "[instagram][error] HTTP redirect to home page (https://www.instagram.com/)"
             )

      assert Lolek.CookieMonitor.auth_error?(
               "ERROR: [youtube] abc: Sign in to confirm you're not a bot"
             )
    end

    test "does not take other failures as rejected logins" do
      # gallery-dl fails like this for logged-in X sessions with valid cookies.
      refute Lolek.CookieMonitor.auth_error?(
               "[twitter][error] Failed to extract 'ondemand.s.…a.js' key"
             )

      refute Lolek.CookieMonitor.auth_error?({:command_timeout, "gallery-dl", 1000})
      refute Lolek.CookieMonitor.auth_error?("HTTP Error 404: Not Found")
    end
  end

  describe "alerts" do
    test "tells about all problems in one message, at most once in 24 hours" do
      monitor = start_monitor()

      Lolek.CookieMonitor.report_failure(
        "https://www.instagram.com/p/abc/",
        "HttpError: '401 Unauthorized'",
        monitor
      )

      assert_receive {:send_message, 42, text, []}
      assert text =~ "- Instagram: the site rejected the cookies (401 Unauthorized)."
      assert text =~ "Send a fresh cookies.txt file"
      refute text =~ "X:"

      # A second problem in the same 24 hours waits for the next alert.
      Lolek.CookieMonitor.report_failure(
        "https://x.com/a/status/1",
        "login required",
        monitor
      )

      Lolek.CookieMonitor.check_now(monitor)
      refute_receive {:send_message, _, _, _}, 100
    end

    test "keeps the time of the last alert after a restart" do
      monitor = start_monitor()

      Lolek.CookieMonitor.report_failure(
        "https://www.instagram.com/p/a/",
        "login required",
        monitor
      )

      assert_receive {:send_message, 42, _text, []}
      # The call waits until the monitor saved the time of the alert.
      Lolek.CookieMonitor.check_now(monitor)

      stop_supervised!(Lolek.CookieMonitor)
      monitor = start_monitor()

      Lolek.CookieMonitor.report_failure(
        "https://www.instagram.com/p/a/",
        "login required",
        monitor
      )

      Lolek.CookieMonitor.check_now(monitor)

      refute_receive {:send_message, _, _, _}, 100
    end

    test "tells about expired cookies and new problems after an install", %{tmp_dir: tmp_dir} do
      cookies_path = Path.join(tmp_dir, "configured.txt")
      expired_at = System.os_time(:second) - 60
      File.write!(cookies_path, cookie_line(".x.com", "auth_token", expired_at))
      Application.put_env(:lolek, :gallery_dl_cookies_file, cookies_path)

      monitor = start_monitor()

      assert_receive {:send_message, 42, text, []}
      assert text =~ ~r/- X: the cookies expired on \d{4}-\d{2}-\d{2}\./

      File.rm!(cookies_path)
      Lolek.CookieMonitor.cookies_installed(monitor)

      Lolek.CookieMonitor.report_failure(
        "https://www.instagram.com/p/a/",
        "login required",
        monitor
      )

      assert_receive {:send_message, 42, text, []}
      assert text =~ "Instagram"
      refute text =~ "X:"
    end

    test "gets the failures of tool runs that used cookies" do
      start_supervised!(Lolek.CookieMonitor)
      url = "https://www.instagram.com/p/a/"
      failure = {:error, {:gallery_dl, [stderr: ["HttpError: '401 Unauthorized'"]]}}

      assert ^failure = Lolek.Cookies.report_failure(failure, [], url)
      Lolek.CookieMonitor.check_now()
      refute_receive {:send_message, _, _, _}, 100

      assert ^failure = Lolek.Cookies.report_failure(failure, ["--cookies", "c.txt"], url)
      assert_receive {:send_message, 42, text, []}
      assert text =~ "Instagram"
    end

    test "ignores failures of sites that are not platforms" do
      monitor = start_monitor()
      Lolek.CookieMonitor.report_failure("https://example.com/a", "login required", monitor)
      Lolek.CookieMonitor.check_now(monitor)

      refute_receive {:send_message, _, _, _}, 100
    end
  end

  defp start_monitor do
    start_supervised!({Lolek.CookieMonitor, name: nil})
  end
end

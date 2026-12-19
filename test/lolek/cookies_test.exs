defmodule Lolek.CookiesTest do
  use ExUnit.Case

  import Lolek.Test.AdminTelegram, only: [cookie_line: 3]

  @day 24 * 60 * 60

  setup %{tmp_dir: tmp_dir} do
    Lolek.Test.AdminTelegram.setup_env(tmp_dir)
  end

  describe "install/1" do
    @tag :tmp_dir
    test "keeps only the cookies of the supported sites" do
      future = System.os_time(:second) + 100 * @day

      content =
        Enum.join(
          [
            "# Netscape HTTP Cookie File",
            cookie_line(".instagram.com", "sessionid", future),
            cookie_line("#HttpOnly_.x.com", "auth_token", future),
            cookie_line(".bank.example", "session", future),
            cookie_line(".allegro.pl", "parcel", 0),
            cookie_line("mail.google.com", "SID", future),
            "not a cookie line"
          ],
          "\r\n"
        )

      assert {:ok, %{kept: 2, removed: 3, logins: logins}} = Lolek.Cookies.install(content)
      assert %{instagram: {:ok, %DateTime{}}, twitter: {:ok, %DateTime{}}} = logins

      saved = File.read!(Lolek.Cookies.uploaded_path())
      assert String.starts_with?(saved, "# Netscape HTTP Cookie File\n")
      assert saved =~ "instagram.com"
      assert saved =~ "auth_token"
      refute saved =~ "bank.example"
      refute saved =~ "allegro.pl"
      refute saved =~ "google.com"
      refute saved =~ "\r"
      assert File.stat!(Lolek.Cookies.uploaded_path()).mode |> Bitwise.band(0o777) == 0o600
    end

    @tag :tmp_dir
    test "adds the first line that Python's cookie jar needs" do
      content = cookie_line(".youtube.com", "SID", 0)

      assert {:ok, %{logins: %{youtube: {:ok, nil}}}} = Lolek.Cookies.install(content)
      assert File.read!(Lolek.Cookies.uploaded_path()) =~ ~r/\A# Netscape HTTP Cookie File\n/
    end

    @tag :tmp_dir
    test "rejects files without cookies of the supported sites" do
      assert {:error, _reason} = Lolek.Cookies.install("hello")
      assert {:error, _reason} = Lolek.Cookies.install(cookie_line(".bank.example", "s", 0))
      assert {:error, _reason} = Lolek.Cookies.install(<<0xFF, 0xFE>>)
      assert {:error, _reason} = Lolek.Cookies.install(String.duplicate("a", 1_000_001))
      refute File.exists?(Lolek.Cookies.uploaded_path())
    end
  end

  describe "login_states/1" do
    @tag :tmp_dir
    test "tells which login cookies expired or expire soon", %{tmp_dir: tmp_dir} do
      now = System.os_time(:second)
      cookies_path = Path.join(tmp_dir, "configured.txt")

      File.write!(
        cookies_path,
        Enum.join(
          [
            cookie_line(".instagram.com", "sessionid", now - @day),
            cookie_line(".x.com", "auth_token", now + 2 * @day),
            cookie_line(".youtube.com", "SID", now + 100 * @day),
            cookie_line(".youtube.com", "__Secure-3PSID", now + 50 * @day),
            cookie_line(".instagram.com", "csrftoken", now - 10 * @day)
          ],
          "\n"
        )
      )

      Application.put_env(:lolek, :gallery_dl_cookies_file, cookies_path)

      assert %{
               instagram: {:expired, _expired_at},
               twitter: {:expires_soon, _soon_at},
               youtube: {:ok, youtube_at}
             } = states = Lolek.Cookies.login_states(DateTime.utc_now())

      # The earliest login cookie of a platform counts.
      assert DateTime.to_unix(youtube_at) == now + 50 * @day
      refute Map.has_key?(states, :facebook)
    end
  end

  describe "path/1" do
    @tag :tmp_dir
    test "uses the newer of the configured and the uploaded file", %{tmp_dir: tmp_dir} do
      configured = Path.join(tmp_dir, "configured.txt")
      File.write!(configured, cookie_line(".x.com", "auth_token", 0))
      Application.put_env(:lolek, :yt_dlp_cookies_file, configured)

      assert Lolek.Cookies.path(:yt_dlp) == configured
      assert Lolek.Cookies.path(:gallery_dl) == nil

      {:ok, _result} = Lolek.Cookies.install(cookie_line(".x.com", "auth_token", 0))
      File.touch!(configured, System.os_time(:second) - 60)

      assert Lolek.Cookies.path(:yt_dlp) == Lolek.Cookies.uploaded_path()
      assert Lolek.Cookies.path(:gallery_dl) == Lolek.Cookies.uploaded_path()

      File.touch!(configured, System.os_time(:second) + 60)
      assert Lolek.Cookies.path(:yt_dlp) == configured
    end

    @tag :tmp_dir
    test "gives yt-dlp a copy that changes with the source file", %{tmp_dir: tmp_dir} do
      configured = Path.join(tmp_dir, "configured.txt")
      File.write!(configured, "first")
      File.touch!(configured, System.os_time(:second) - 60)
      Application.put_env(:lolek, :yt_dlp_cookies_file, configured)

      assert ["--cookies", copy] = Lolek.Cookies.yt_dlp_args()
      assert File.read!(copy) == "first"

      File.write!(configured, "second")
      File.touch!(configured, System.os_time(:second))

      assert ["--cookies", ^copy] = Lolek.Cookies.yt_dlp_args()
      assert File.read!(copy) == "second"
    end
  end
end

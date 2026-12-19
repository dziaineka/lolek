defmodule Lolek.CookieUploadTest do
  use ExUnit.Case

  import Lolek.Test.AdminTelegram, only: [cookie_line: 3]

  setup %{tmp_dir: tmp_dir} do
    Lolek.Test.AdminTelegram.setup_env(tmp_dir)
  end

  describe "upload?/1" do
    @tag :tmp_dir
    test "accepts only files from the admin in a private chat" do
      assert Lolek.CookieUpload.upload?(message(42, 42, "private"))
      refute Lolek.CookieUpload.upload?(message(7, 7, "private"))
      refute Lolek.CookieUpload.upload?(message(-100, 42, "supergroup"))
      refute Lolek.CookieUpload.upload?(%{message(42, 42, "private") | document: nil})

      Application.put_env(:lolek, :admin_chat_id, nil)
      refute Lolek.CookieUpload.upload?(message(42, 42, "private"))
    end
  end

  describe "install/1" do
    @tag :tmp_dir
    test "installs the cookies, deletes the message, and replies with the logins" do
      future = System.os_time(:second) + 30 * 24 * 60 * 60

      Application.put_env(
        :lolek,
        :admin_test_file,
        {:ok,
         Enum.join(
           [
             cookie_line(".instagram.com", "sessionid", future),
             cookie_line(".bank.example", "session", future)
           ],
           "\n"
         )}
      )

      assert :ok = Lolek.CookieUpload.install(message(42, 42, "private"))

      assert_receive {:download_file, "file-id"}
      assert_receive {:delete_message, 42, 5}
      assert_receive {:send_message, 42, text, []}
      assert text =~ "Lolek uses the new cookies now"
      assert text =~ "kept 1 cookies"
      assert text =~ "removed 1 cookies"
      assert text =~ ~r/- Instagram: valid until \d{4}-\d{2}-\d{2}\./
      assert text =~ "Lolek deleted your message with the file."
      refute text =~ "secret-value"

      assert File.read!(Lolek.Cookies.uploaded_path()) =~ "instagram.com"
    end

    @tag :tmp_dir
    test "deletes the message also when the file is not valid" do
      Application.put_env(:lolek, :admin_test_file, {:ok, "not cookies"})

      Lolek.CookieUpload.install(message(42, 42, "private"))

      assert_receive {:delete_message, 42, 5}
      assert_receive {:send_message, 42, text, []}
      assert text =~ "Lolek did not install the file."
      refute File.exists?(Lolek.Cookies.uploaded_path())
    end

    @tag :tmp_dir
    test "does not download a file that is too large" do
      message = message(42, 42, "private")
      message = %{message | document: %{message.document | file_size: 2_000_000}}

      Lolek.CookieUpload.install(message)

      refute_receive {:download_file, _}
      assert_receive {:send_message, 42, text, []}
      assert text =~ "too large"
    end
  end

  defp message(chat_id, user_id, chat_type) do
    %ExGram.Model.Message{
      message_id: 5,
      date: System.os_time(:second),
      chat: %ExGram.Model.Chat{id: chat_id, type: chat_type},
      from: %ExGram.Model.User{id: user_id, is_bot: false, first_name: "Admin"},
      document: %ExGram.Model.Document{
        file_id: "file-id",
        file_unique_id: "unique",
        file_size: 100
      }
    }
  end
end

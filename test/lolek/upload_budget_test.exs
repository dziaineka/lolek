defmodule Lolek.UploadBudgetTest do
  use ExUnit.Case, async: true

  describe "video_targets/2" do
    test "gives the videos the same bitrate" do
      videos = [
        %{path: "a.mp4", size: 300, duration: 10},
        %{path: "b.mp4", size: 300, duration: 30}
      ]

      assert Lolek.UploadBudget.video_targets(videos, 200) == %{"a.mp4" => 50, "b.mp4" => 150}
    end

    test "keeps small videos and gives their unused share to the other videos" do
      videos = [
        %{path: "small.mp4", size: 10, duration: 10},
        %{path: "large.mp4", size: 500, duration: 10}
      ]

      assert Lolek.UploadBudget.video_targets(videos, 200) == %{"large.mp4" => 190}
    end

    test "returns no targets when the videos fit" do
      videos = [%{path: "a.mp4", size: 100, duration: 10}]
      assert Lolek.UploadBudget.video_targets(videos, 100) == %{}
    end

    test "returns targets of zero or less when the budget is too small" do
      videos = [%{path: "a.mp4", size: 100, duration: 10}]
      assert %{"a.mp4" => target} = Lolek.UploadBudget.video_targets(videos, -5)
      assert target <= 0
    end
  end

  describe "take_within/2" do
    test "keeps the files in order and omits the files that do not fit" do
      files = [{"a", 40}, {"b", 50}, {"c", 20}, {"d", 10}]
      assert Lolek.UploadBudget.take_within(files, 70) == {["a", "c", "d"], ["b"]}
    end
  end
end

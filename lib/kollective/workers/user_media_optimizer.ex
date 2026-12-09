defmodule Kollective.Workers.UserMediaOptimizer do
  use Oban.Worker, queue: :media, max_attempts: 3

  alias Kollective.Repo
  alias Kollective.Accounts.User

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"user_id" => id, "asset_type" => "avatar"}}) do
    user = Repo.get!(User, id)
    process_avatar(user)
  end

  def perform(%Oban.Job{args: %{"user_id" => id, "asset_type" => "cover"}}) do
    user = Repo.get!(User, id)
    process_cover(user)
  end

  # ─── AVATAR COMPRESSION PROCESSING SUITE ───
  # Uploads are optimized by MediaProxyController before this job could run.
  # Never re-encode an already-persisted URL: doing so used to replace the
  # permanent CDN/proxy URL with an unreachable Waffle S3 URL, causing avatars
  # to disappear after a short delay.
  defp process_avatar(%User{avatar_url: avatar_url} = user) do
    case asset_file_name(avatar_url) do
      file_name when is_binary(file_name) and file_name != "" ->
        if permanent_media_url?(file_name), do: :ok, else: do_process_avatar(user, file_name)

      _ ->
        :ok
    end
  end

  defp do_process_avatar(%User{} = user, input_url) do
    optimized_path = "/tmp/avatar_opt_#{user.id}.jpg"

    try do
      with {:ok, %{status: 200, body: raw_bytes}} <- Req.get(input_url),
           :ok <- File.write(optimized_path, raw_bytes),
           :ok <- compress_avatar_file(optimized_path),
           {:ok, processed_filename} <-
             Kollective.Media.UserAvatar.store(
               {%{path: optimized_path, filename: "avatar.jpg"}, user}
             ) do
        final_cdn_url =
          processed_filename
          |> then(&Kollective.Media.UserAvatar.url({&1, user}, :original))
          |> Kollective.Storage.permanent_media_url()

        user
        |> Ecto.Changeset.change(%{avatar_url: final_cdn_url})
        |> Repo.update()

        :ok
      else
        error -> {:error, "Avatar asset compression exception: #{inspect(error)}"}
      end
    after
      File.rm(optimized_path)
    end
  end

  # ─── COVER BANNER COMPRESSION PROCESSING SUITE ───
  defp process_cover(%User{cover_image_url: cover_image_url} = user) do
    case asset_file_name(cover_image_url) do
      file_name when is_binary(file_name) and file_name != "" ->
        if permanent_media_url?(file_name), do: :ok, else: do_process_cover(user, file_name)

      _ ->
        :ok
    end
  end

  defp do_process_cover(%User{} = user, input_url) do
    optimized_path = "/tmp/cover_opt_#{user.id}.jpg"

    try do
      with {:ok, %{status: 200, body: raw_bytes}} <- Req.get(input_url),
           :ok <- File.write(optimized_path, raw_bytes),
           :ok <- compress_cover_file(optimized_path),
           {:ok, processed_filename} <-
             Kollective.Media.UserCover.store(
               {%{path: optimized_path, filename: "cover.jpg"}, user}
             ) do
        final_cdn_url =
          processed_filename
          |> then(&Kollective.Media.UserCover.url({&1, user}, :original))
          |> Kollective.Storage.permanent_media_url()

        user
        |> Ecto.Changeset.change(%{cover_image_url: final_cdn_url})
        |> Repo.update()

        :ok
      else
        error -> {:error, "Cover asset compression exception: #{inspect(error)}"}
      end
    after
      File.rm(optimized_path)
    end
  end

  defp asset_file_name(%{file_name: file_name}), do: file_name
  defp asset_file_name(file_name) when is_binary(file_name), do: file_name
  defp asset_file_name(_), do: nil

  defp permanent_media_url?(value) when is_binary(value) do
    String.starts_with?(value, ["http://", "https://", "/"])
  end

  # 🚀 ImageMagick Transformation Call Loops
  defp compress_avatar_file(path) do
    try do
      import Mogrify

      open(path)
      |> resize_to_limit("400x400^")
      |> custom("gravity", "center")
      |> custom("extent", "400x400")
      |> custom("interlace", "plane")
      |> custom("strip")
      |> quality(86)
      |> save(in_place: true)

      :ok
    rescue
      err -> {:error, err}
    end
  end

  defp compress_cover_file(path) do
    try do
      import Mogrify

      open(path)
      |> resize_to_limit("1200x400>")
      |> custom("interlace", "plane")
      |> custom("strip")
      |> quality(82)
      |> save(in_place: true)

      :ok
    rescue
      err -> {:error, err}
    end
  end
end

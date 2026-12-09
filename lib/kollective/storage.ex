defmodule Kollective.Storage do
  @moduledoc """
  Central helper module for managing Cloudflare R2 / S3 Object Storage configuration and endpoint resolution.

  Profile media must persist as *permanent* public URLs. This module is the
  single source of truth for turning stored object keys (or legacy URLs) into
  stable CDN/proxy URLs and for stripping any short-lived S3 signature
  parameters (`X-Amz-Expires`, `X-Amz-Signature`, …).
  """

  @placeholder_values ["", "null", "undefined", "[cropped upload image]"]

  @doc """
  Returns the active R2/S3 bucket name.
  Defaults to "kollective".
  """
  def bucket_name do
    Application.get_env(:kollective, :r2_bucket) ||
      System.get_env("R2_BUCKET_NAME") ||
      Application.get_env(:waffle, :bucket) ||
      "kollective"
  end

  @doc """
  Returns the active R2 key prefix.
  In :test and :e2e environments, defaults to "kollective-test".
  """
  def prefix do
    Application.get_env(:kollective, :r2_prefix) ||
      System.get_env("R2_PREFIX") ||
      System.get_env("R2_TEST_PREFIX") ||
      if Mix.env() in [:test, :e2e], do: "kollective-test", else: nil
  end

  @doc """
  Builds an object key with the environment prefix (if configured).
  Always standardizes on forward slashes for S3 / R2 keys.
  """
  def object_key(path) do
    case prefix() do
      nil ->
        String.trim_leading(path, "/")

      "" ->
        String.trim_leading(path, "/")

      p ->
        clean_prefix = String.trim(p, "/")
        clean_path = String.trim_leading(path, "/")
        "#{clean_prefix}/#{clean_path}"
    end
  end

  @doc """
  Returns the active permanent public base URL for serving uploaded assets.

  Priority: `R2_PUBLIC_URL` → `PUBLIC_MEDIA_URL` → `R2_PUBLIC_DOMAIN` →
  app config → the same-origin `/media` proxy. Never returns a signed URL.
  """
  def cdn_domain do
    [
      System.get_env("R2_PUBLIC_URL"),
      System.get_env("PUBLIC_MEDIA_URL"),
      System.get_env("R2_PUBLIC_DOMAIN"),
      Application.get_env(:kollective, :r2_public_domain)
    ]
    |> Enum.find(fn value -> is_binary(value) and String.trim(value) != "" end)
    |> case do
      nil ->
        "/media"

      value ->
        value = value |> String.trim() |> String.trim_trailing("/")

        # The raw R2/S3 API endpoint is private and must never be used as an
        # <img src>. Fall back to the same-origin media proxy if misconfigured.
        if object_storage_api_host?(URI.parse(value).host), do: "/media", else: value
    end
  end

  @doc """
  Whether media uploads must hard-fail when R2 persistence fails.

  Production fails closed so an ephemeral local copy can never masquerade as
  durable storage. Development/test fall back to the local media directory so
  a bad/rotated R2 credential does not block profile editing.
  """
  def r2_strict? do
    System.get_env("MEDIA_STRICT_R2") == "true" or Mix.env() == :prod
  end

  @doc """
  Directory used for local media persistence in dev. Override with
  `MEDIA_LOCAL_DIR` so containers can point at a persistent volume instead of
  the ephemeral release priv directory.
  """
  def local_media_dir do
    case System.get_env("MEDIA_LOCAL_DIR") do
      value when is_binary(value) and value != "" -> Path.expand(value)
      _ -> Path.expand("priv/static/media")
    end
  end

  @doc """
  Converts a stored object key, a legacy URL, or a Waffle attachment struct into
  a permanent public media URL.

  Signed S3/R2 URLs are rebuilt against the configured public CDN/proxy, and
  any `X-Amz-*` query parameters are removed. Absolute non-S3 URLs (e.g. an
  external avatar host) are preserved.
  """
  def permanent_media_url(nil), do: nil

  def permanent_media_url(%{file_name: file_name}), do: permanent_media_url(file_name)

  def permanent_media_url(value) when is_binary(value) do
    value = String.trim(value)

    cond do
      String.downcase(value) in @placeholder_values ->
        nil

      String.starts_with?(value, ["http://", "https://"]) ->
        normalize_absolute_media_url(value)

      String.starts_with?(value, "/") ->
        strip_signed_query(value)

      true ->
        join_cdn(value)
    end
  end

  def permanent_media_url(_), do: nil

  @doc """
  Convenience alias used by serializers.
  """
  def media_url(value), do: permanent_media_url(value)

  defp normalize_absolute_media_url(url) do
    uri = URI.parse(url)

    if signed_query?(uri.query) or object_storage_api_host?(uri.host) do
      case key_from_uri(uri) do
        nil -> strip_signed_query(url)
        key -> join_cdn(key)
      end
    else
      url
    end
  end

  defp join_cdn(key) do
    "#{cdn_domain()}/#{String.trim_leading(key, "/")}"
  end

  defp key_from_uri(%URI{path: path}) when is_binary(path) do
    key = String.trim_leading(path, "/")

    key =
      case String.split(key, "/", parts: 2) do
        [bucket, rest] when rest != "" ->
          if bucket == bucket_name(), do: rest, else: key

        _ ->
          key
      end

    if key == "", do: nil, else: key
  end

  defp key_from_uri(_), do: nil

  defp strip_signed_query(url) when is_binary(url) do
    uri = URI.parse(url)

    if signed_query?(uri.query) do
      remaining =
        (uri.query || "")
        |> URI.query_decoder()
        |> Enum.reject(fn {key, _value} -> signed_key?(key) end)
        |> URI.encode_query()

      %URI{uri | query: if(remaining == "", do: nil, else: remaining)}
      |> URI.to_string()
    else
      url
    end
  end

  defp signed_query?(nil), do: false

  defp signed_query?(query) when is_binary(query) do
    query
    |> URI.query_decoder()
    |> Enum.any?(fn {key, _value} -> signed_key?(key) end)
  end

  defp signed_key?(key) do
    normalized = String.downcase(to_string(key))

    String.starts_with?(normalized, "x-amz-") or
      String.starts_with?(normalized, "x-goog-") or
      normalized in ["signature", "awsaccesskeyid", "googleaccessid"]
  end

  defp object_storage_api_host?(nil), do: false

  defp object_storage_api_host?(host) do
    normalized = String.downcase(host)

    String.ends_with?(normalized, ".r2.cloudflarestorage.com") or
      String.ends_with?(normalized, ".s3.amazonaws.com") or
      normalized in ["s3.amazonaws.com", "r2.cloudflarestorage.com"]
  end
end

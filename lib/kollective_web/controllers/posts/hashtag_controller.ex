# lib/kollective_web/controllers/posts/hashtag_controller.ex
defmodule KollectiveWeb.HashtagController do
  use KollectiveWeb, :controller
  alias Kollective.Posts.Posts
  alias Kollective.Hashtags.Hashtags
  alias KollectiveWeb.HashtagJSON

  # GET /api/v1/timelines/tag/:tag and GET /api/v1/hashtags/:tag
  # Accessible optional parameters: ?cursor=01J0A...&limit=20&scope=local|state|country
  def show(conn, %{"tag" => tag_name} = params) do
    current_user = conn.assigns.current_user

    %{
      entries: entries,
      next_cursor: next_cursor,
      has_more: has_more,
      post_count: post_count,
      tag: normalized_tag
    } = Posts.list_hashtag_timeline(current_user, tag_name, params)

    is_following = Hashtags.is_following_tag?(current_user, tag_name)

    conn
    |> put_status(:ok)
    |> json(
      HashtagJSON.timeline(
        normalized_tag,
        entries,
        next_cursor,
        is_following,
        %{has_more: has_more, post_count: post_count}
      )
    )
  end

  # POST /api/v1/tags/:tag/follow
  def follow(conn, %{"tag" => tag_identifier}) do
    current_user = conn.assigns.current_user
    {:ok, tag_name} = Hashtags.follow_tag(current_user, tag_identifier)

    conn
    |> put_status(:ok)
    |> json(HashtagJSON.show(tag_name, true))
  end

  # POST /api/v1/tags/:tag/unfollow
  def unfollow(conn, %{"tag" => tag_identifier}) do
    current_user = conn.assigns.current_user
    {:ok, tag_name} = Hashtags.unfollow_tag(current_user, tag_identifier)

    conn
    |> put_status(:ok)
    |> json(HashtagJSON.show(tag_name, false))
  end

  # GET /api/v1/followed_tags
  def followed_tags(conn, _params) do
    current_user = conn.assigns.current_user
    tags = Hashtags.list_followed_tags(current_user)

    conn
    |> put_status(:ok)
    |> json(HashtagJSON.list_followed(tags))
  end

  @doc """
  GET /api/discovery/hashtag
  Extracts the hashtag parameter from the raw HTTP URL query string.
  Feeds the frontend endless scrolling discovery grid seamlessly.
  """
  def show_by_query(conn, %{"tag" => tag_name} = params) do
    current_user = conn.assigns.current_user

    %{
      entries: entries,
      next_cursor: next_cursor,
      has_more: has_more,
      post_count: post_count,
      tag: normalized_tag
    } = Posts.list_hashtag_timeline(current_user, tag_name, params)

    is_following = Hashtags.is_following_tag?(current_user, tag_name)

    conn
    |> put_status(:ok)
    |> json(
      HashtagJSON.timeline(
        normalized_tag,
        entries,
        next_cursor,
        is_following,
        %{has_more: has_more, post_count: post_count}
      )
    )
  end

  # Fallback catch-all guard pattern matching malformed empty clicks
  def show_by_query(conn, _params) do
    conn
    |> put_status(:bad_request)
    |> json(HashtagJSON.missing_tag_error())
  end
end

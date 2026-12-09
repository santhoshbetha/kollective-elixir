defmodule Kollective.Trending.Trends do
  @moduledoc """
  Country-aware, time-decayed trending hashtag engine.

  Hashtags are aggregated across public posts in a short recent window
  (72 hours) and widened to 14 days when local volume is still too sparse.
  Ranking deliberately rewards distinct voices over raw post volume so a
  single account cannot hijack a trend by spamming one tag.

  Results are cached per country/limit for a few minutes so homepage
  sidebar reads stay sub-millisecond.
  """

  import Ecto.Query

  alias Kollective.Repo
  alias Kollective.Hashtags.Hashtag
  alias Kollective.Posts.{Like, Post}

  @cache :trending_cache
  @cache_ttl :timer.minutes(5)

  @recent_window_hours 72
  @wide_window_days 14
  @minimum_local_tags 3
  @rising_ratio 0.4

  @country_aliases %{
    "us" => "US",
    "usa" => "US",
    "u.s." => "US",
    "u.s.a." => "US",
    "united states" => "US",
    "united states of america" => "US",
    "america" => "US",
    "in" => "IN",
    "ind" => "IN",
    "india" => "IN",
    "gb" => "GB",
    "uk" => "GB",
    "u.k." => "GB",
    "united kingdom" => "GB",
    "great britain" => "GB",
    "ca" => "CA",
    "canada" => "CA",
    "au" => "AU",
    "australia" => "AU",
    "de" => "DE",
    "germany" => "DE",
    "fr" => "FR",
    "france" => "FR",
    "jp" => "JP",
    "japan" => "JP",
    "mx" => "MX",
    "mexico" => "MX",
    "es" => "ES",
    "spain" => "ES",
    "br" => "BR",
    "brazil" => "BR",
    "ar" => "AR",
    "argentina" => "AR",
    "bo" => "BO",
    "bolivia" => "BO",
    "cl" => "CL",
    "chile" => "CL",
    "co" => "CO",
    "colombia" => "CO",
    "ve" => "VE",
    "venezuela" => "VE",
    "uy" => "UY",
    "uruguay" => "UY",
    "pe" => "PE",
    "peru" => "PE",
    "py" => "PY",
    "paraguay" => "PY"
  }

  @country_names %{
    "US" => "USA",
    "IN" => "INDIA",
    "GB" => "UK",
    "CA" => "CANADA",
    "AU" => "AUSTRALIA",
    "DE" => "GERMANY",
    "FR" => "FRANCE",
    "JP" => "JAPAN",
    "MX" => "MEXICO",
    "ES" => "SPAIN",
    "BR" => "BRAZIL",
    "AR" => "ARGENTINA",
    "BO" => "BOLIVIA",
    "CL" => "CHILE",
    "CO" => "COLOMBIA",
    "VE" => "VENEZUELA",
    "UY" => "URUGUAY",
    "PE" => "PERU",
    "PY" => "PARAGUAY",
    "GLOBAL" => "GLOBAL"
  }

  @doc """
  Returns country-scoped trending hashtags.

  Options:

    * `:country` - ISO-2 code, country name, or `"global"` to force global scope
    * `:limit` - max number of trends to return (1..50, defaults to 10)
  """
  def list_trending_hashtags(opts \\ []) do
    country = normalize_country(opts[:country])
    limit = normalize_limit(opts[:limit])
    cache_key = {:trending_hashtags, country || :global, limit}

    case Cachex.get(@cache, cache_key) do
      {:ok, nil} ->
        result = compute(country, limit)
        Cachex.put(@cache, cache_key, result, ttl: @cache_ttl)
        result

      {:ok, cached} ->
        cached

      _ ->
        compute(country, limit)
    end
  end

  @doc """
  Normalizes a country code/name into a canonical ISO-2 upper-case code.
  Returns `nil` for unknown/global values.
  """
  def normalize_country(nil), do: nil
  def normalize_country(""), do: nil

  def normalize_country(value) when is_binary(value) do
    key = value |> String.trim() |> String.downcase()

    case Map.get(@country_aliases, key) do
      nil ->
        if Regex.match?(~r/^[a-z]{2}$/, key), do: String.upcase(key), else: nil

      country ->
        country
    end
  end

  def normalize_country(_), do: nil

  @doc "Human-friendly display name for a resolved scope code."
  def country_name(nil), do: "GLOBAL"
  def country_name(country), do: Map.get(@country_names, country, String.upcase(country))

  defp compute(country, limit) do
    {trends, scope_country} = gather(country, limit)

    %{
      trends: trends,
      scope_country: scope_country,
      scope_country_name: country_name(scope_country)
    }
  end

  # Explicit global scope: try the recent window, then widen once.
  defp gather(nil, limit), do: gather_global(limit)

  defp gather(country, limit) do
    recent = aggregate(country, window_start_hours(@recent_window_hours)) |> rank(country, limit)

    cond do
      length(recent) >= @minimum_local_tags ->
        {recent, country}

      true ->
        widened = aggregate(country, window_start_days(@wide_window_days)) |> rank(country, limit)

        if length(widened) >= @minimum_local_tags do
          {widened, country}
        else
          gather_global(limit)
        end
    end
  end

  defp gather_global(limit) do
    recent = aggregate(nil, window_start_hours(@recent_window_hours)) |> rank("GLOBAL", limit)

    trends =
      if length(recent) >= @minimum_local_tags do
        recent
      else
        aggregate(nil, window_start_days(@wide_window_days)) |> rank("GLOBAL", limit)
      end

    {trends, "GLOBAL"}
  end

  defp aggregate(country, since) do
    day_ago = DateTime.add(DateTime.utc_now(), -24, :hour)

    query =
      from(p in Post,
        join: ph in "posts_hashtags",
        on: ph.post_id == p.id,
        join: h in Hashtag,
        on: h.id == ph.hashtag_id,
        left_join: l in Like,
        on: l.post_id == p.id,
        left_join: rb in Post,
        on: rb.reblog_of_id == p.id and is_nil(rb.deleted_at),
        left_join: rp in Post,
        on: rp.in_reply_to_id == p.id and is_nil(rp.deleted_at),
        where: p.status == :published,
        where: is_nil(p.deleted_at),
        where: p.visibility == "public",
        where: p.inserted_at >= ^since,
        group_by: [h.id, h.name],
        select: %{
          name: h.name,
          pulses_count: count(p.id, :distinct),
          unique_authors_count: count(p.user_id, :distinct),
          recent_pulses:
            fragment(
              "COUNT(DISTINCT CASE WHEN ? >= ? THEN ? END)",
              p.inserted_at,
              ^day_ago,
              p.id
            ),
          likes_count: count(l.id, :distinct),
          reblogs_count: count(rb.id, :distinct),
          replies_count: count(rp.id, :distinct)
        }
      )

    query =
      if country,
        do:
          from(p in query,
            where: fragment("lower(?)", p.origin_country) in ^country_variants(country)
          ),
        else: query

    Repo.all(query)
  end

  defp country_variants(country) do
    aliases =
      for {alias_name, canonical} <- @country_aliases, canonical == country, do: alias_name

    Enum.uniq([String.downcase(country) | aliases])
  end

  defp rank(rows, country, limit) do
    rows
    |> Enum.map(&build_trend(&1, country))
    |> Enum.sort_by(fn trend ->
      {-trend.score, -trend.pulses_count, trend.normalized_tag}
    end)
    |> Enum.take(limit)
  end

  defp build_trend(row, country) do
    pulses = row.pulses_count || 0
    voices = row.unique_authors_count || 0
    recent = row.recent_pulses || 0

    engagement =
      (row.likes_count || 0) + (row.reblogs_count || 0) + (row.replies_count || 0)

    # Distinct voices dominate the score; raw pulses only move it logarithmically
    # so a single account posting 50 times cannot outweigh broad participation.
    score =
      voices * 5.0 +
        :math.log2(pulses + 1) * 1.5 +
        engagement * 0.35 +
        recent * 0.5

    rising_fast = recent > 0 and recent * 100 > pulses * 100 * @rising_ratio

    %{
      tag: row.name,
      normalized_tag: row.name,
      pulses_count: pulses,
      unique_authors_count: voices,
      engagement_count: engagement,
      recent_pulses_count: recent,
      rising_fast: rising_fast,
      score: Float.round(score, 4),
      country: country
    }
  end

  defp normalize_limit(nil), do: 10

  defp normalize_limit(value) when is_integer(value), do: value |> max(1) |> min(50)

  defp normalize_limit(value) when is_binary(value) do
    case Integer.parse(value) do
      {num, _} -> normalize_limit(num)
      :error -> 10
    end
  end

  defp normalize_limit(_), do: 10

  defp window_start_hours(hours), do: DateTime.add(DateTime.utc_now(), -hours, :hour)
  defp window_start_days(days), do: DateTime.add(DateTime.utc_now(), -days, :day)
end

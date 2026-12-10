defmodule Kollective.Locations.CountryStates do
  @moduledoc """
  Canonical state/province lookup used to validate that a submitted state
  belongs to the user's registered country.

  Mirrors `kollective-fe/src/data/countryStates.json` so the Settings dropdown
  and the backend enforce exactly the same vocabulary.
  """

  @us_states ~w(
    Alabama Alaska Arizona Arkansas California Colorado Connecticut Delaware
    Florida Georgia Hawaii Idaho Illinois Indiana Iowa Kansas Kentucky Louisiana
    Maine Maryland Massachusetts Michigan Minnesota Mississippi Missouri Montana
    Nebraska Nevada New_Hampshire New_Jersey New_Mexico New_York North_Carolina
    North_Dakota Ohio Oklahoma Oregon Pennsylvania Rhode_Island South_Carolina
    South_Dakota Tennessee Texas Utah Vermont Virginia Washington West_Virginia
    Wisconsin Wyoming
  )
             |> Enum.map(&String.replace(&1, "_", " "))

  @us_codes ~w(
    AL AK AZ AR CA CO CT DE FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO
    MT NE NV NH NJ NM NY NC ND OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY DC
  )

  @in_states ~w(
    Andhra_Pradesh Arunachal_Pradesh Assam Bihar Chhattisgarh Goa Gujarat Haryana
    Himachal_Pradesh Jharkhand Karnataka Kerala Madhya_Pradesh Maharashtra Manipur
    Meghalaya Mizoram Nagaland Odisha Punjab Rajasthan Sikkim Tamil_Nadu Telangana
    Tripura Uttar_Pradesh Uttarakhand West_Bengal Delhi Jammu_and_Kashmir Ladakh
    Puducherry
  )
             |> Enum.map(&String.replace(&1, "_", " "))

  @ca_states [
    "Alberta",
    "British Columbia",
    "Manitoba",
    "New Brunswick",
    "Newfoundland and Labrador",
    "Nova Scotia",
    "Ontario",
    "Prince Edward Island",
    "Quebec",
    "Saskatchewan",
    "Northwest Territories",
    "Nunavut",
    "Yukon"
  ]

  @gb_states ["England", "Scotland", "Wales", "Northern Ireland"]

  @mx_states [
    "Aguascalientes",
    "Baja California",
    "Baja California Sur",
    "Campeche",
    "Chiapas",
    "Chihuahua",
    "Coahuila",
    "Colima",
    "Durango",
    "Guanajuato",
    "Guerrero",
    "Hidalgo",
    "Jalisco",
    "Mexico City",
    "Mexico State",
    "Michoacán",
    "Morelos",
    "Nayarit",
    "Nuevo León",
    "Oaxaca",
    "Puebla",
    "Querétaro",
    "Quintana Roo",
    "San Luis Potosí",
    "Sinaloa",
    "Sonora",
    "Tabasco",
    "Tamaulipas",
    "Tlaxcala",
    "Veracruz",
    "Yucatán",
    "Zacatecas"
  ]

  @au_states [
    "New South Wales",
    "Victoria",
    "Queensland",
    "Western Australia",
    "South Australia",
    "Tasmania",
    "Australian Capital Territory",
    "Northern Territory"
  ]

  @de_states [
    "Baden-Württemberg",
    "Bavaria",
    "Berlin",
    "Brandenburg",
    "Bremen",
    "Hamburg",
    "Hesse",
    "Lower Saxony",
    "Mecklenburg-Vorpommern",
    "North Rhine-Westphalia",
    "Rhineland-Palatinate",
    "Saarland",
    "Saxony",
    "Saxony-Anhalt",
    "Schleswig-Holstein",
    "Thuringia"
  ]

  @br_states [
    "Acre",
    "Alagoas",
    "Amapá",
    "Amazonas",
    "Bahia",
    "Ceará",
    "Distrito Federal",
    "Espírito Santo",
    "Goiás",
    "Maranhão",
    "Mato Grosso",
    "Mato Grosso do Sul",
    "Minas Gerais",
    "Pará",
    "Paraíba",
    "Paraná",
    "Pernambuco",
    "Piauí",
    "Rio de Janeiro",
    "Rio Grande do Norte",
    "Rio Grande do Sul",
    "Rondônia",
    "Roraima",
    "Santa Catarina",
    "São Paulo",
    "Sergipe",
    "Tocantins"
  ]

  @states %{
    "US" => @us_states,
    "CA" => @ca_states,
    "IN" => @in_states,
    "GB" => @gb_states,
    "MX" => @mx_states,
    "AU" => @au_states,
    "DE" => @de_states,
    "BR" => @br_states
  }

  @country_aliases %{
    "us" => "US",
    "usa" => "US",
    "u.s." => "US",
    "u.s.a." => "US",
    "united states" => "US",
    "united states of america" => "US",
    "america" => "US",
    "ca" => "CA",
    "canada" => "CA",
    "in" => "IN",
    "india" => "IN",
    "republic of india" => "IN",
    "bharat" => "IN",
    "gb" => "GB",
    "uk" => "GB",
    "u.k." => "GB",
    "united kingdom" => "GB",
    "great britain" => "GB",
    "mx" => "MX",
    "mexico" => "MX",
    "au" => "AU",
    "australia" => "AU",
    "de" => "DE",
    "germany" => "DE",
    "br" => "BR",
    "brazil" => "BR"
  }

  @doc "Normalizes an ISO code or full country name to a canonical ISO code."
  def normalize_country(nil), do: "US"

  def normalize_country(country) do
    key =
      country
      |> to_string()
      |> String.trim()
      |> String.downcase()

    Map.get(@country_aliases, key) || String.upcase(key)
  end

  @doc "Returns the canonical states/provinces for a country."
  def states_for(country) do
    Map.get(@states, normalize_country(country), [])
  end

  @doc "True when the state belongs to the country (or the country has no curated list)."
  def valid_state?(country, state) do
    states = states_for(country)
    candidate = normalize_token(state)

    cond do
      candidate == "" ->
        false

      states == [] ->
        true

      Enum.any?(states, &(normalize_token(&1) == candidate)) ->
        true

      normalize_country(country) == "US" and
          String.upcase(String.trim(to_string(state))) in @us_codes ->
        true

      true ->
        false
    end
  end

  @doc "Downcased, diacritic-insensitive token used for state comparisons."
  def normalize_token(nil), do: ""

  def normalize_token(value) do
    value
    |> to_string()
    |> String.trim()
    |> String.normalize(:nfd)
    |> String.replace(~r/[\x{0300}-\x{036F}]/u, "")
    |> String.downcase()
  end
end

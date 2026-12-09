defmodule Kollective.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  require Logger

  @impl true
  def start(_type, _args) do
    topologies =
      Application.get_env(:libcluster, :topologies, [])
      |> sanitize_topologies()

    children = [
      KollectiveWeb.Telemetry,
      Kollective.Repo,

      # Cachex handles the token cache from the vouch system, which is used for secure token-based authentication.
      Supervisor.child_spec({Cachex, :vouch_secure_tokens}, id: :cachex_vouch_secure_tokens),
      {Phoenix.PubSub, name: Kollective.PubSub},

      # Oban automatically picks up your Buffer module configurations when it boots!
      {Oban, Application.fetch_env!(:kollective, Oban)},

      # Start the Phoenix Presence supervisor tracking pool
      # Presence supervisor must boot right after PubSub servers mount
      KollectiveWeb.Presence,

      # Boots up your ultra-fast in-memory flags cache engine [1.4]
      Kollective.Admin.FeatureFlags,
      {DNSCluster, query: Application.get_env(:kollective, :dns_cluster_query) || :ignore},

      # 🛡️ THE CACHEX FIREWALL BUCKET:
      # Configures an in-memory cache explicitly for IP blacklisting
      # 🛡️ 2. THE BLACKLIST FIREWALL CACHE (FIXED FOR CACHEX v3.4)
      # We define a custom worker map to safely override the process ID
      # and force the supervisor to invoke start_link/2 cleanly
      %{
        id: :kollective_cache_worker,
        start:
          {Cachex, :start_link, [:kollective_cache, [janitor: [interval: :timer.minutes(5)]]]},
        type: :worker
      },

      # 1️⃣ libcluster handles the underlying Erlang network connectivity nodes discovery
      {Cluster.Supervisor, [topologies, [name: Kollective.ClusterSupervisor]]},

      # 2️⃣ 🚀 MNESIA MATRIX SYNC COORDINATOR: Locks schemas and table replication rules instantly
      {Kollective.Database.MnesiaClusterCoordinator, []},

      # 3. 🚀 AUTOMATED REHYDRATION RE-SEED LAYER ENGINE:
      # Instantly heals blank or disconnected nodes upon re-joining libcluster heartbeats
      Kollective.Database.MnesiaRehydrationEngine,

      # 🚀 IN-MEMORY RUNTIME CACHE (e.g. rate-limiting token buckets)
      Supervisor.child_spec({Cachex, :kollective_runtime_cache}, id: :cachex_runtime_cache),

      # 🚀 TRENDING CACHE: country-scoped hashtag rankings (5 minute TTL)
      Supervisor.child_spec({Cachex, :trending_cache}, id: :cachex_trending_cache),

      # 4. 🚀 LEASE REAPER: Automatically frees expired incident moderation locks
      Kollective.Database.MnesiaLeaseReaper,

      # Start a worker by calling: Kollective.Worker.start_link(arg)
      # {Kollective.Worker, arg},
      # Start to serve requests, typically the last entry
      KollectiveWeb.Endpoint
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Kollective.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    KollectiveWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp sanitize_topologies(topologies) when is_list(topologies) do
    Enum.filter(topologies, fn {_name, topo_config} ->
      strategy = Keyword.get(topo_config, :strategy)

      if strategy == Cluster.Strategy.Gossip do
        config = Keyword.get(topo_config, :config, [])
        port = Keyword.get(config, :port, 45892)

        # Pre-flight check: attempt to bind the UDP port before libcluster crashes the app
        case :gen_udp.open(port, [:binary, reuseaddr: true]) do
          {:ok, socket} ->
            :gen_udp.close(socket)
            true

          {:error, :eaddrinuse} ->
            Logger.warning(
              "⚠️ [LIBCLUSTER]: Port #{port} is already in use by another instance or node. Skipping gossip clustering topology to prevent boot crash."
            )

            false

          {:error, reason} ->
            Logger.warning(
              "⚠️ [LIBCLUSTER]: Socket check on port #{port} returned #{inspect(reason)}."
            )

            true
        end
      else
        true
      end
    end)
  end

  defp sanitize_topologies(_), do: []
end

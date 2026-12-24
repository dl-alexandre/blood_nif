defmodule BloodNif.Precompiled do
  @moduledoc false
  # Fetches a prebuilt library named by a checksum file that ships with the package.
  #
  # The checksum file is the trust anchor: it holds a SHA-256 for every library and the
  # stubs that go with them. It is read as Erlang terms, never evaluated as code.

  @doc "Settings when a prebuilt library should be used, or nil to build from source."
  def settings(opts, crate, module) do
    with [_ | _] = settings <- opts[:precompiled],
         settings = Keyword.validate!(settings, [:base_url, :version]),
         version = Keyword.fetch!(settings, :version),
         base_url = Keyword.fetch!(settings, :base_url),
         false <- String.ends_with?(version, "-dev"),
         false <- build_forced?() do
      %{
        base_url: String.trim_trailing(base_url, "/"),
        version: version,
        crate: crate,
        module: module,
        checksum_file: Path.expand(checksum_name(module))
      }
    else
      _ -> nil
    end
  end

  def build_forced?, do: System.get_env("BLOOD_NIF_BUILD") in ["1", "true"]

  def checksum_name(module), do: "checksum-#{module}.term"

  @doc "Installs the library for this machine. Returns `:unavailable` if none was published."
  def install!(settings, out) do
    checksums = read_checksums!(settings)

    case pick(Map.keys(checksums.libraries), target(), nif_version()) do
      nil ->
        :unavailable

      key ->
        %{file: file, sha256: sha256} = checksums.libraries[key]
        cached = fetch!(settings, file, sha256)
        library = "#{settings.crate}-#{binary_part(sha256, 0, 16)}"
        BloodNif.Compiler.install!(%{crate: settings.crate, out: out}, cached, library)
        {library, checksums.stubs}
    end
  end

  defp read_checksums!(%{checksum_file: file} = settings) do
    checksums =
      case :file.consult(file) do
        {:ok, [%{libraries: _, stubs: _, version: _, module: _} = checksums]} ->
          checksums

        {:error, :enoent} ->
          Mix.raise(
            "#{Path.basename(file)} is missing. Set BLOOD_NIF_BUILD=1 to build from source"
          )

        _ ->
          Mix.raise("#{file} is not a blood_nif checksum file")
      end

    if checksums.version != settings.version or checksums.module != settings.module do
      Mix.raise(
        "#{Path.basename(file)} is for #{checksums.module} #{checksums.version}, " <>
          "not #{settings.module} #{settings.version}. Run mix blood_nif.checksum again"
      )
    end

    checksums
  end

  # An earlier minor version of the NIF API loads in a later VM, but not the reverse.
  @doc false
  def pick(keys, target, nif_version) do
    keys
    |> Enum.filter(fn {key_target, {major, minor}} ->
      key_target == target and major == elem(nif_version, 0) and minor <= elem(nif_version, 1)
    end)
    |> Enum.max(fn -> nil end)
  end

  def nif_version do
    [major, minor] = :erlang.system_info(:nif_version) |> List.to_string() |> String.split(".")
    {String.to_integer(major), String.to_integer(minor)}
  end

  def target, do: :erlang.system_info(:system_architecture) |> List.to_string() |> target()

  @doc false
  def target(architecture) do
    cpu =
      case architecture |> String.split("-") |> hd() do
        cpu when cpu in ["arm64", "aarch64"] -> "aarch64"
        cpu when cpu in ["amd64", "x86_64"] -> "x86_64"
        other -> other
      end

    os =
      cond do
        architecture =~ "darwin" -> "apple-darwin"
        architecture =~ "linux-musl" -> "linux-musl"
        architecture =~ ~r/linux-gnu$/ -> "linux-gnu"
        true -> "unsupported"
      end

    "#{cpu}-#{os}"
  end

  def file_name(crate, version, target, {major, minor}),
    do: "#{crate}-v#{version}-nif-#{major}.#{minor}-#{target}.so"

  def sha256(content), do: :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)

  defp fetch!(settings, file, sha256) do
    cache = Path.join(cache_dir(), sha256)

    if valid?(cache, sha256) do
      cache
    else
      url = "#{settings.base_url}/#{file}"
      content = get!(url)

      if sha256(content) != sha256 do
        Mix.raise(
          "#{url} does not match its checksum. Expected #{sha256}, got #{sha256(content)}"
        )
      end

      File.mkdir_p!(Path.dirname(cache))
      staged = "#{cache}.#{System.pid()}"
      File.write!(staged, content)
      File.rename!(staged, cache)
      cache
    end
  end

  defp cache_dir do
    System.get_env("BLOOD_NIF_CACHE_DIR") ||
      List.to_string(:filename.basedir(:user_cache, ~c"blood_nif"))
  end

  # Checked on every use, so a damaged cache heals itself.
  defp valid?(cache, sha256) do
    case File.read(cache) do
      {:ok, content} -> sha256(content) == sha256
      _ -> false
    end
  end

  @doc false
  def get!("file://" <> path = url) do
    case File.read(path) do
      {:ok, content} -> content
      {:error, reason} -> Mix.raise("cannot read #{url}: #{:file.format_error(reason)}")
    end
  end

  def get!("https://" <> _ = url) do
    {:ok, _} = Application.ensure_all_started([:inets, :ssl])

    tls = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      depth: 4,
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    options = [ssl: tls, connect_timeout: 15_000, timeout: 120_000]

    case :httpc.request(:get, {String.to_charlist(url), []}, options, body_format: :binary) do
      {:ok, {{_, 200, _}, _, body}} -> body
      {:ok, {{_, status, _}, _, _}} -> Mix.raise("#{url} answered #{status}")
      {:error, reason} -> Mix.raise("cannot download #{url}: #{inspect(reason)}")
    end
  end

  def get!(url), do: Mix.raise("the precompiled :base_url must use https, got: #{url}")
end

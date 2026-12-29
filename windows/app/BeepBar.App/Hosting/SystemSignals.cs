using System.Diagnostics;
using BeepBar.Core.Interop;
using Windows.Networking.Connectivity;
using Windows.System.Power;

namespace BeepBar.App;

/// <summary>
/// Network and energy saver, from Windows events only (B2: no polling). The state is read on the event's own thread
/// and handed to the UI thread; one lock keeps a slower, older reading from arriving after a newer one.
/// </summary>
internal sealed class SystemSignals : IDisposable
{
    private readonly IUiDispatcher _ui;
    private readonly Action<bool, bool> _network;
    private readonly Action<bool> _power;
    private readonly Lock _order = new();

    public SystemSignals(IUiDispatcher ui, Action<bool, bool> network, Action<bool> power)
    {
        _ui = ui;
        _network = network;
        _power = power;
        Task.Run(() =>
        {
            Try(() => PowerManager.EnergySaverStatusChanged += OnPowerChanged);
            Try(() => OnPowerChanged(null, null!));
            // Last, and whatever became of the power state: the first network report lets a due sync start.
            Try(() => NetworkInformation.NetworkStatusChanged += OnNetworkChanged);
            OnNetworkChanged(null!);
        });
    }

    private static void Try(Action action)
    {
        try { action(); }
        catch (Exception error) { Debug.WriteLine(error); } // without its service Windows refuses; the engine keeps its default
    }

    private void OnNetworkChanged(object sender)
    {
        lock (_order)
        {
            var (reachable, metered) = ReadNetwork();
            _ui.TryEnqueue(() => _network(reachable, metered));
        }
    }

    private void OnPowerChanged(object? sender, object e)
    {
        lock (_order)
        {
            bool lowPower = PowerManager.EnergySaverStatus == EnergySaverStatus.On;
            _ui.TryEnqueue(() => _power(lowPower));
        }
    }

    private static (bool Reachable, bool Metered) ReadNetwork()
    {
        try
        {
            var profile = NetworkInformation.GetInternetConnectionProfile();
            // Any connection counts, as NWPath does on the Mac. Windows' "Internet access" is a probe some networks
            // block, and a wrong "offline" would stop every automatic sync; a failed sync only retries.
            if (profile is null || profile.GetNetworkConnectivityLevel() == NetworkConnectivityLevel.None) return (false, false);
            var cost = profile.GetConnectionCost();
            return (true, cost.NetworkCostType is NetworkCostType.Fixed or NetworkCostType.Variable || cost.Roaming || cost.BackgroundDataUsageRestricted);
        }
        catch (Exception error) // the profile can disappear between two calls; Windows then raises another change
        {
            Debug.WriteLine(error);
            return (false, false);
        }
    }

    public void Dispose()
    {
        NetworkInformation.NetworkStatusChanged -= OnNetworkChanged;
        PowerManager.EnergySaverStatusChanged -= OnPowerChanged;
    }
}

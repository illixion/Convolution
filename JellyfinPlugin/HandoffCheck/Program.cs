using Jellyfin.Plugin.AtmosObjects;

int fails = 0;
void Check(bool ok, string what) { if (!ok) { fails++; Console.WriteLine("FAIL: " + what); } else Console.WriteLine("ok:   " + what); }

var now = DateTimeOffset.UtcNow;
var service = new HandoffService(() => now);
var alice = Guid.NewGuid();
var bob = Guid.NewGuid();
var item = new HandoffTarget("item", Guid.NewGuid().ToString(), null, "Episode");
var link = new HandoffTarget("link", null, "hypnos://play?url=https%3A%2F%2Fexample.com%2Fv.mp4&t=90", "A stream");

Check(service.Publish(alice, "tv", "Living Room", item, 12.5), "a Jellyfin item is accepted");
Check(service.Publish(alice, "phone", "iPhone", link, 90), "a hypnos link is accepted");
Check(service.Peers(alice, "tv").Select(p => p.DeviceId).SequenceEqual(new[] { "phone" }), "peers leave out the asking device");
Check(service.Peers(alice, null).Count == 2, "no exclusion lists every device");
Check(service.Peers(bob, null).Count == 0, "another user sees nothing");

now += TimeSpan.FromSeconds(10);
service.Publish(alice, "tv", "Living Room", item, 22.5);
Check(service.Peers(alice, "phone").Single().PositionSeconds == 22.5, "republishing renews the position");
Check(service.Peers(alice, null).First().DeviceId == "tv", "newest first");

service.Clear(alice, "tv");
Check(service.Peers(alice, null).Select(p => p.DeviceId).SequenceEqual(new[] { "phone" }), "clearing removes the entry");

now += HandoffService.Lifetime + TimeSpan.FromSeconds(1);
Check(service.Peers(alice, null).Count == 0, "an entry that isn't renewed expires");

Check(!service.Publish(alice, "x", "d", new HandoffTarget("link", null, "https://example.com/v.mp4", "t"), 0), "an https link is refused: only hypnos://");
Check(!service.Publish(alice, "x", "d", new HandoffTarget("link", null, "javascript:alert(1)", "t"), 0), "a script link is refused");
Check(!service.Publish(alice, "x", "d", new HandoffTarget("item", "not-a-guid", null, "t"), 0), "an item id that isn't a GUID is refused");
Check(!service.Publish(alice, "x", "d", new HandoffTarget("other", null, null, "t"), 0), "an unknown kind is refused");
Check(!service.Publish(alice, "", "d", item, 0), "an empty device id is refused");
Check(service.Publish(alice, "n", "d", item, double.NaN) && service.Peers(alice, null).Single().PositionSeconds == 0, "a NaN position becomes 0");
Check(service.Publish(alice, "t", new string('x', 500), new HandoffTarget("item", item.ItemId, null, new string('y', 5000)), 1)
    && service.Peers(alice, "n").Single().DeviceName.Length == 128, "long names are clipped");

var crowded = new HandoffService(() => now);
for (int i = 0; i < 16; i++) crowded.Publish(alice, "d" + i, "d", item, 0);
Check(!crowded.Publish(alice, "overflow", "d", item, 0), "a user can't hold more than 16 devices");
Check(crowded.Publish(alice, "d3", "d", item, 5), "an existing device can still renew when full");

Console.WriteLine(fails == 0 ? "all checks passed" : $"{fails} failed");
return fails == 0 ? 0 : 1;

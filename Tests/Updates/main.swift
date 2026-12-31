import Foundation

func feed(_ channel: String, _ url: String) -> UpdateFeed? {
  UpdateFeed(["iLandUpdateChannel": channel, "SUFeedURL": url])
}

let local = feed("local", "http://127.0.0.1:47753/appcast.xml")!
let production = "https://updates.example.org/iLand/"
let stable = feed("stable", production + "stable/appcast.xml")!
let beta = feed("beta", production + "beta/appcast.xml")!
let archive = "iLand-0.1.42-53-arm64.dmg"
for source in [local, stable, beta] {
  let url = URL(string: archive, relativeTo: source.url)!.absoluteURL
  precondition(source.accepts(url))
  precondition(source.accepts(URL(string: url.absoluteString, relativeTo: source.url)))
  precondition(!source.accepts(URL(string: "https://other.example.org/" + archive)))
  precondition(!source.accepts(url.appendingPathExtension("pkg")))
}
precondition(!stable.accepts(URL(string: production + "beta/" + archive)))
precondition(!local.accepts(URL(string: production + "stable/" + archive)))
precondition(feed("stable", "http://updates.example.org/stable/appcast.xml") == nil)
precondition(feed("stable", beta.url.absoluteString) == nil)
precondition(feed("local", "http://192.168.1.10:47753/appcast.xml") == nil)
precondition(feed("local", stable.url.absoluteString) == nil)
precondition(feed("stable", "https://user@updates.example.org/stable/appcast.xml") == nil)
print("PASS: update channel isolation, loopback development, HTTPS release and same-directory DMGs")

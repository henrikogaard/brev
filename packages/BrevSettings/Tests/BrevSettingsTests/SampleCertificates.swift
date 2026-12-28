/*
 Brev - Mail Client for macOS and iOS
 Copyright (c) 2026 Brev contributors

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software and associated documentation files (the "Software"), to deal
 in the Software without restriction, including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, and to permit persons to whom the Software is
 furnished to do so, subject to the conditions in the LICENSE file.
 */

@testable import BrevSettings
import Foundation
import Testing

/// A self-signed certificate for smime-test@brev.example, made for these tests and used nowhere else.
enum SampleCertificates {
    static let password = "brevtest"

    /// The certificate with its private key, in a file locked with ``password``.
    static let locked = Data(base64Encoded: """
    MIIK2gIBAzCCCogGCSqGSIb3DQEHAaCCCnkEggp1MIIKcTCCBLoGCSqGSIb3DQEHBqCCBKswggSnAgEAMIIEoAYJKoZIhvcNAQcBMF8GCSqGSIb3DQEF
    DTBSMDEGCSqGSIb3DQEFDDAkBBBYijFxo3EZs1SfWtXYZK10AgIIADAMBggqhkiG9w0CCQUAMB0GCWCGSAFlAwQBKgQQFO7UJ05A/QCqODvnmzRPRoCC
    BDAycJJcu4eaBuXoYJ3KO8z8IHrc018i7klY9+pwF3/spBiR9Zq1uycde3Kenavg/DhLHVmolLFrnjHrgo8GGTSP3MSYkvKZJXhVFnVbehd0fe2c4m/V
    yLGfqWnR9Wd5tqDhh5NJ/2Ql4XrqYjQ48XKdKJvYH9ZJv5xefnHtqbj05J6ktfwe4A4otU7/5zi2QzkXKwlDfKlqFKC5ApNTJ7lMKaZMbOKELmoWhgk6
    c7oQmkHukD1HIwMjlysBI+y+L5lf0RH/m5bjL4PPb730uO8FCMppYRxrVuC7AOxxh6MRNUv8IdvUvGVYDaWRvXKLoEPQV1vu6EJyQi4I0unuf5RhRwN5
    VyBlxT1oJnmrM5cv7IAu7jLmlA9Kz9BV0ku6b8X9HGBAqQhXYs12RyCV3ntZ3Ov+hL8gCfQ9my/Py8NAey9apVToy1oYyO8sub02KnmgLLIdfPVjA+B4
    beXLMev4Fr9qJQUoORJMSLF14rAEYSz3EFnVGOddljpRWvdU5mrkRsUmVd0z8oZuODLm1IRrK2s3YRqa7uEfYwBfKANI2KrNLTNFBKaU07JbsUZTX+yr
    +VF8CEpl/2M79ZsurV8JMsg4BojOmSOhzwUS9NwHsU2beKI6F6JrZhbbjd7qdbF1t1JICBC+zmfHdHEvmsxa1MM4BdeSDjEwb7cy+17Bx7JnFskA1jux
    BZX15yjseIIs7GHR/lG5wCNhbnQPvVmNzc0Q0FJnQ8KILNr6UaHkKJ1+QQHu8qRJ8n49hwTf6fVxzKGrHMYyw3Lc5fTvGU/9brIglXV2YOVf1RD5khY2
    A2nQfVV5aJQFJH+DUj0rgWRRe9lxgpIhHKwCJaWmlJ93b8AXX+Bw281j6NRsp0mfx2gnnJV2wRnRLobN+dZJ/xtzURXgmxbCryVwBvQVXWvt+BMjRFuz
    1WWJRF6M3Una4k6Zmq3kVAeI3QkEpCRAuXiP4JufE9F10gFe1cYwTr/KSu58H5b+TGxLRH4hZy5Hf/1XiNANiVru35/xHYiAzqcPM8meeOCkzmHUpUdl
    3OopV2Wa5jRNNi5Zg/FZSMfjarq7Lv+8+dk8/1y4Z0MexgX58ttQSt+2T3brWjxOy2TEfvH1/VRVOobcKmdzrLbkMwH8XZXo29HTDrUjZ5HBC3RBRPBE
    3dvJFto4eUX02At6TvUo0fAmKU6OcgMdyIhIjrOk5lVb+ExKUevqDDU1fUV7D7NtsDMhE6jcsXC8yBh2U3Xt8aKHsZYHMlfDS5/3YkRFOeQKo0ipfa3P
    rn4Sl/lVcWObDEpi642BVwg4qdYyeEpYxtozcMK8zJ2XT35Gt96B8ko3Uq5eV/pfn27Z7twt4xN/5LuXB2YPW18RgHyviieCxBhJP/kzIySBeaD7lT6/
    8yq0EsOPoYRutndh6CfA3BL33V0E1oF0J7d4A4O7MIIFrwYJKoZIhvcNAQcBoIIFoASCBZwwggWYMIIFlAYLKoZIhvcNAQwKAQKgggU5MIIFNTBfBgkq
    hkiG9w0BBQ0wUjAxBgkqhkiG9w0BBQwwJAQQ6WUK48ZJM3MzZCZpjyr2LAICCAAwDAYIKoZIhvcNAgkFADAdBglghkgBZQMEASoEENbHnVrDGMynymD+
    dGfJdbIEggTQH7Bn3zTc1i6aWXbaDV7o4ECvvTcjgY/icttcz69F4jaDXQ1UPpjGdfW177NLdd4+VtWoPui0FeNJgzAkbnZMzj37NwsvkD1j1Z+eSwEn
    WssTHGH6z9F7mF6mPbJfiBsW/smTx/PB8Eh/ecd+YwXwm4yfbXBMctMDPHc08obFJFxfReF1cUJE2XAReFnZqNCyhjBhMp2OF8CeHHSxY2LfIt5bJ4J8
    ehYd4lc+VuefbFmSv4XleM4sVgwllNdOjkzBogCbRY1BpkJ8oJhGtXg7c6GrI39n+b90t26SSEiy5ChVWuOeOpp9ixaNCEl/hFqSAkQmW+UN4q012nNq
    VoF5365UERO4JqlpG16x2jBCbSjcEA0fyvxXqtinn1LqOyGh+iFs/QYfWpdg3d0W/sAhv7HPI8LE8koLI0T0+FruWeQ6zTnNoGHryPGXQNt7qe8H95KX
    7r6gzL3i/S7UM/JHwEgonxgUqfqNLIUm0ZAKz4LPjH/Hp5K2Coh6aare1F+25QoWpRmXwJV5ET6WB6oSVC7Z1YFxWfcv2EHvpKHtE75+GRdSAThWVNi6
    g6DipvAEBO7qEM4pA12uzjGsGPg3naUSlDhtP2a3IUqmwOwxFcCNfFpF6eRioAkU2FIsmhQuREhJPP4ixYqZZS3KN5BEv+aPsjsgRp7oRfEWZx1i4Vmj
    lmDqQ3KQ2oY90b9IoCqfop1CVvt/Cdc2rk0J1G5QTsWlOXf2RcIY1fbPWoTqVqrO2OOYfl7lJ6jPYze/M+SI+UVYifB/tdcBN+BWVm1tjtKKqZe1xweU
    n8R+OJZGZw8s/30WRpDsxtQjfMzobV+uWc89FofYi9RUB6ONBFmrKLPG12HCncbC3u0N2hf7hOW7pKyPA+h8AnZ2qZXDi2TRarzQuWF4m2A7JCsklLGI
    2X4uhW/U6OjI3vqmVkoYCH7rOE/9HTj+FpQj+wNn8L0bXfyPbAhB5uy9Cd+1LP7y+bVfkUVeCmg0WcFHnC7vtrBzNTciHJ4/7Ip4alAW1vnsrCwLbLAS
    c3UVg1QkuVZ40dDrQmgQx2FBQjTS4RLTiYPGYF+g1qxYIlnNoqQcYfPhHIzOnJARtccNw1GcAfawT6hRDhW4tpi5dikwZiVwbWLxzRId+wHDdIh33wBu
    Dk8rZvq84bNohkg+c5xDjqyF91yoh8T9u4jrU+XHouuaGVTHDrZ3LXd8bxhQRMCgAxOvG+TeTQhuK7FNxZ6F3/evh+JlTo6gQsQeDKJWtKWLUsLYi22O
    TRk0fKHNt1SYCT8Sid0hRishW1N2JQmltdV9MifUmT/k2Kj0/M5QHW9YvO5F85IvV1eDhqMtoO9Zj6NWkgt/h46c/MNxM11VPOXhJddJeca9iZrS0RSL
    AzRzPq5bbF1q/AJZTYzV4uv7wxp1FsFG2dLEe8j9uNroe6+wnObOvjpZbOgjx1HFuirFF4mde/Px7NV9dgbY0f0yRuLPhsP8A9B4eow32xyxkpZh/IG6
    JfDr15oHxdmJ5MONBnIHql3IT8qaJM+cr+XQ6qiF9F7r+WeuMYzu2QXOd/YB0XMbC8Nbqx/GErbrUoZ9ktnQ1UBZRTwHApDBYPKM3OGmIMBNhK/Wt65w
    ypqM41iJhHi9e4MIflKzbodKYYmyGwsxSDAhBgkqhkiG9w0BCRQxFB4SAEIAcgBlAHYAIABUAGUAcwB0MCMGCSqGSIb3DQEJFTEWBBQ9lfSPF3TSzA+6
    lSL7MM5xz3OHijBJMDEwDQYJYIZIAWUDBAIBBQAEIKhOZ6JI1gCHbavhH82MQJuQv/1LYYpvvA082//Kv+O6BBB0beYJxw1Th/HFzDQk3n0ZAgIIAA==
    """, options: .ignoreUnknownCharacters)!

    /// The certificate alone.
    static var own: SecurityCertificate {
        get throws {
            try #require(SecurityKeyMaterialPayloadDecoder.certificate(inPKCS12: locked, passphrase: password))
        }
    }
}

/// A keychain in memory.
actor SampleKeychain: SecurityKeyMaterialStore {
    struct Locked: Error {}

    private(set) var materials: [String: Data]
    private(set) var passphrases: [String: String] = [:]
    private var isLocked = false

    init(_ materials: [String: Data] = [:]) { self.materials = materials }

    func setLocked(_ isLocked: Bool) { self.isLocked = isLocked }

    func material(for id: String) throws -> Data? {
        if isLocked { throw Locked() }
        return materials[id]
    }

    func setMaterial(_ data: Data, for id: String) throws {
        if isLocked { throw Locked() }
        materials[id] = data
    }

    func deleteMaterial(for id: String) throws {
        if isLocked { throw Locked() }
        materials[id] = nil
        passphrases[id] = nil
    }

    func passphrase(for id: String) throws -> String? { passphrases[id] }
    func setPassphrase(_ passphrase: String, for id: String) throws { passphrases[id] = passphrase }
    func deletePassphrase(for id: String) throws { passphrases[id] = nil }
}

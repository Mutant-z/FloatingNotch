import Combine

public enum Defaults {
    public enum Key { case hideNotchOption }
    public enum Filter { case nowPlayingOnly }
    public static subscript(key: Key) -> Filter { .nowPlayingOnly }
    public static func publisher(_ key: Key) -> Just<Filter> { Just(self[key]) }
}

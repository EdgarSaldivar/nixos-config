"""Tests for the offline Deluge pre-add filename guard."""

import sys
import unittest
from pathlib import Path


sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from deluge_payload.policy import validate_payload  # noqa: E402


class FakeFiles:
    def __init__(self, entries):
        self.entries = entries

    def file_path(self, index):
        return self.entries[index][0]

    def file_size(self, index):
        return self.entries[index][1]


class FakeInfo:
    def __init__(self, entries, name="Release"):
        self.entries = entries
        self.torrent_name = name

    def name(self):
        return self.torrent_name

    def num_files(self):
        return len(self.entries)

    def files(self):
        return FakeFiles(self.entries)


class PayloadPolicyTests(unittest.TestCase):
    def assert_rejected(self, info, options=None, reason=None):
        with self.assertRaises(ValueError) as caught:
            validate_payload(info, {} if options is None else options)
        if reason is not None:
            self.assertEqual(str(caught.exception), reason)
        self.assertNotIn("secret", str(caught.exception).lower())

    def test_benign_media_text_subtitles_and_hidden_file(self):
        info = FakeInfo([
            ("Release/film.mkv", 100),
            ("Release/Samples/clip.mp4", 2),
            ("Release/Subtitles/en.srt", 1),
            ("Release/notes.txt", 0),
            ("Release/.metadata", 0),
        ])
        self.assertIsNone(validate_payload(info, {"file_priorities": [1, 1, 1, 1, 0]}))

    def test_deluge_default_options(self):
        validate_payload(FakeInfo([("Show/episode.mkv", 1)]), {"name": "", "mapped_files": {}})

    def test_all_executable_suffixes_in_nested_pack(self):
        for suffix in ("exe", "scr", "bat", "cmd", "com", "ps1", "msi",
                       "lnk", "pif", "vbs", "js", "hta", "sh", "desktop", "appimage",
                       "bash", "zsh", "run", "command", "app", "pkg"):
            with self.subTest(suffix=suffix):
                info = FakeInfo([
                    ("Release/film.mkv", 100),
                    ("Release/Samples/secret.PAYLOAD." + suffix.upper(), 1),
                ])
                self.assert_rejected(info, {"file_priorities": [1, 0]}, "executable payload")

    def test_disguised_executable_suffixes(self):
        for path in ("film.exe.zip", ".exe", "film.exe .txt", "dir.scr/film.mkv"):
            with self.subTest(path=path):
                self.assert_rejected(FakeInfo([(path, 1)]), reason="executable payload")

    def test_trailing_spaces_dots_and_unsafe_separators(self):
        for path in ("film.mkv ", "film.mkv\u00a0", "film.mkv.", "dir. /film.mkv",
                     "../film.mkv", "dir/../film.mkv", "dir//film.mkv",
                     "/film.mkv", "C:/film.mkv", "dir\\film.mkv",
                     "dir\\..\\film.mkv", "film.mkv:stream", "CON.txt"):
            with self.subTest(path=path):
                self.assert_rejected(FakeInfo([(path, 1)]), reason="unsafe payload path")

    def test_control_and_format_characters(self):
        for path in ("film\x00.mkv", "film\n.mkv", "film\u202eexe.mkv"):
            with self.subTest(path=path):
                self.assert_rejected(FakeInfo([(path, 1)]), reason="unsafe payload path")

    def test_self_extracting_markers(self):
        for path in ("Movie [SelfExtract Bundle]/film.mkv", "bundle.sfx.7z", "bundle-self-extracting.zip",
                     "self_extract/archive.zip", "sample/file.sfx"):
            with self.subTest(path=path):
                self.assert_rejected(FakeInfo([(path, 1)]), reason="self-extracting payload")

    def test_sound_effects_and_media_titles_are_not_launchers(self):
        validate_payload(FakeInfo([("sample/SFX/film.mkv", 1), ("Show.Run.E01.mkv", 2),
                                   ("example.com.release.mp4", 3)]), {})

    def test_original_and_mapped_paths_are_both_checked(self):
        original = FakeInfo([("safe/movie.mkv", 1), ("safe/secret.exe", 1)])
        self.assert_rejected(original, {"mapped_files": {1: "safe/movie2.mkv"}},
                             "executable payload")

        safe = FakeInfo([("safe/movie.mkv", 1), ("safe/sub.srt", 1)])
        self.assert_rejected(safe, {"mapped_files": {"1": "other/secret.cmd"}},
                             "executable payload")
        self.assert_rejected(safe, {"mapped_files": ["safe/movie.mkv", "../sub.srt"]},
                             "unsafe payload path")
        self.assertIsNone(validate_payload(safe, {"mapped_files": {1: "other/sub.srt"}}))

    def test_original_and_override_names_are_checked(self):
        safe = FakeInfo([("movie.mkv", 1)])
        self.assert_rejected(FakeInfo([("movie.mkv", 1)], name="secret.exe"),
                             {"name": "Movie"}, "executable payload")
        self.assert_rejected(safe, {"name": "../secret"}, "unsafe payload path")
        self.assert_rejected(safe, {"name": "folder/name"}, "unsafe payload path")

    def test_invalid_metadata_and_mappings(self):
        safe = FakeInfo([("movie.mkv", 1)])
        for options in (None, {"mapped_files": {2: "x.mkv"}},
                        {"mapped_files": {True: "x.mkv"}},
                        {"mapped_files": {"0": "x.mkv", 0: "y.mkv"}},
                        {"mapped_files": ["x.mkv", "y.mkv"]},
                        {"mapped_files": "x.mkv"}):
            with self.subTest(options=options):
                self.assert_rejected(safe, options if options is not None else [],
                                     "invalid torrent metadata")
        self.assert_rejected(FakeInfo([]), reason="invalid torrent metadata")
        self.assert_rejected(FakeInfo([("movie.mkv", -1)]),
                             reason="invalid torrent metadata")
        self.assert_rejected(FakeInfo([(None, 1)]), reason="unsafe payload path")

    def test_broken_libtorrent_access_is_sanitized(self):
        class BrokenInfo:
            def name(self):
                raise RuntimeError("secret metadata")

        self.assert_rejected(BrokenInfo(), reason="invalid torrent metadata")


if __name__ == "__main__":
    unittest.main()

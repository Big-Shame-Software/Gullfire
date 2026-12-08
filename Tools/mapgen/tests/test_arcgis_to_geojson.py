"""ArcGIS feature-layer downloader (Tools/mapgen/arcgis_to_geojson.py): the layer description checks, id batching,
licence lookup, retries, short answers, the feature limit, cleaning of server text, and main. A fake server answers
urlopen; nothing makes a network request and time.sleep is replaced, so nothing waits."""
import contextlib
import io
import json
import os
import tempfile
import unittest
import urllib.error
import urllib.parse
from unittest import mock

from mapgen import arcgis_to_geojson as arc

LAYER = "https://gis.example.org/arcgis/rest/services/Bldg/FeatureServer/0"
SERVICE = "https://gis.example.org/arcgis/rest/services/Bldg/FeatureServer"
ITEM_ID = "0123456789abcdef0123456789abcdef"            # real ArcGIS item ids are 32 hex digits
ITEM = f"https://www.arcgis.com/sharing/rest/content/items/{ITEM_ID}?f=json"
BBOX = (-90.10, 29.90, -90.00, 30.00)         # W, S, E, N
IDS = [5, 1, 4, 2, 3, 7, 6]                    # unsorted on purpose

LAYER_INFO = {
    "name": "Bldg",
    "geometryType": "esriGeometryPolygon",
    "maxRecordCount": 3,
    "supportedQueryFormats": "JSON, geoJSON",
    "objectIdField": "OBJECTID",
    "fields": [{"name": "OBJECTID", "type": "esriFieldTypeOID"},
               {"name": "HEIGHT", "type": "esriFieldTypeDouble"}],
    "copyrightText": "Some Agency",
}
SERVICE_INFO = {"serviceItemId": ITEM_ID}
ITEM_INFO = {"title": "T", "licenseInfo": "<p>This work is licensed under CC BY 4.0</p>",
             "accessInformation": "Credit X"}


def ring(i):
    x = -90.1 + i * 0.001
    return [[x, 29.9], [x + 0.0002, 29.9], [x + 0.0002, 29.9002], [x, 29.9002], [x, 29.9]]


def feature(i, properties=None):
    return {"type": "Feature", "properties": {"OBJECTID": i, "HEIGHT": i * 10} if properties is None else properties,
            "geometry": {"type": "Polygon", "coordinates": [ring(i)]}}


def feature_collection(ids):
    return {"type": "FeatureCollection", "features": [feature(i) for i in ids]}


class Reply:
    """What urlopen returns: a context manager whose read(amt) returns the body (at most amt bytes)."""

    def __init__(self, body=b""):
        self.body = body

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def read(self, amt=None):
        return self.body if amt is None else self.body[:amt]


class FakeArcGIS:
    """Stands in for urllib.request.urlopen. Records every call as (kind, url, params) and answers from the
    *_info attributes. self.faults[kind] is a list used up in order before the normal answer: an exception is
    raised, a dict is returned as the JSON body, and bytes are returned as the raw body."""

    def __init__(self):
        self.calls = []
        self.layer_info = dict(LAYER_INFO)
        self.service_info = dict(SERVICE_INFO)
        self.item_info = dict(ITEM_INFO)
        self.faults = {}

    def kind(self, url, params):
        if url == LAYER + "?f=json":
            return "layer"
        if url == SERVICE + "?f=json":
            return "service"
        if url == ITEM:
            return "item"
        if url == LAYER + "/query" and params.get("returnIdsOnly") == "true":
            return "ids"
        if url == LAYER + "/query" and "objectIds" in params:
            return "features"
        raise AssertionError(f"unexpected request: {url} {params}")

    def __call__(self, req, timeout=None):
        url = req.full_url
        params = dict(urllib.parse.parse_qsl(req.data.decode())) if req.data else {}
        kind = self.kind(url, params)
        self.calls.append((kind, url, params))
        queue = self.faults.get(kind)
        if queue:
            item = queue.pop(0)
            if isinstance(item, BaseException):
                raise item
            if isinstance(item, bytes):
                return Reply(item)
            return Reply(json.dumps(item).encode())
        answers = {"layer": self.layer_info, "service": self.service_info, "item": self.item_info,
                   "ids": {"objectIds": IDS}}
        if kind == "features":
            ids = [int(x) for x in params["objectIds"].split(",")]
            return Reply(json.dumps(feature_collection(ids)).encode())
        return Reply(json.dumps(answers[kind]).encode())

    def of(self, kind):
        return [(url, params) for k, url, params in self.calls if k == kind]


def http_error(url, code, headers=None):
    return urllib.error.HTTPError(url, code, "reason", headers, None)


class Base(unittest.TestCase):
    def setUp(self):
        self.server = FakeArcGIS()
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.urlopen = self.patch("urllib.request.urlopen", new=self.server)
        self.sleep = self.patch("time.sleep")
        self.lines = []

    def patch(self, *args, **kw):
        p = mock.patch(*args, **kw)
        m = p.start()
        self.addCleanup(p.stop)
        return m

    def feature_batches(self):
        return [[int(x) for x in p["objectIds"].split(",")] for _, p in self.server.of("features")]

    def download(self, **kw):
        kw.setdefault("log", self.lines.append)
        return arc.download(LAYER, BBOX, **kw)

    def sleeps(self):
        return [c.args[0] for c in self.sleep.call_args_list if c.args[0] >= 5]


class Download(Base):
    def test_returns_all_seven_features_in_id_order(self):
        fc, info, _ = self.download()
        self.assertEqual(fc["type"], "FeatureCollection")
        self.assertEqual([f["properties"]["OBJECTID"] for f in fc["features"]], [1, 2, 3, 4, 5, 6, 7])
        self.assertEqual(info["name"], "Bldg")

    def test_default_batches_are_sorted_and_capped_at_the_record_limit(self):
        self.download()
        self.assertEqual(self.feature_batches(), [[1, 2, 3], [4, 5, 6], [7]])

    def test_batch_two_makes_batches_of_two(self):
        self.download(batch=2)
        self.assertEqual(self.feature_batches(), [[1, 2], [3, 4], [5, 6], [7]])

    def test_batch_ten_is_capped_at_three(self):
        self.download(batch=10)
        self.assertEqual(self.feature_batches(), [[1, 2, 3], [4, 5, 6], [7]])

    def test_log_has_copyright_licence_without_tags_and_credit(self):
        _, _, lic = self.download()
        text = "\n".join(self.lines)
        self.assertIn("copyright text: Some Agency", text)
        self.assertIn("licensed under CC BY 4.0", text)
        self.assertNotIn("<p>", text)
        self.assertIn("credit: Credit X", text)
        self.assertEqual(lic["licence"], "This work is licensed under CC BY 4.0")
        self.assertEqual(lic["credit"], "Credit X")

    def test_dataset_and_license_go_into_every_feature(self):
        fc, _, _ = self.download(dataset="D", license="CC-BY-4.0")
        for f in fc["features"]:
            self.assertEqual(f["properties"]["sources"], [{"dataset": "D", "license": "CC-BY-4.0"}])

    def test_without_dataset_no_sources_key_is_added(self):
        fc, _, _ = self.download()
        for f in fc["features"]:
            self.assertNotIn("sources", f["properties"])

    def test_where_and_bbox_reach_the_ids_query(self):
        self.download(where="HEIGHT > 0")
        (_, params), = self.server.of("ids")
        self.assertEqual(params["where"], "HEIGHT > 0")
        self.assertEqual(params["geometry"], "-90.1,29.9,-90.0,30.0")
        self.assertEqual(params["inSR"], "4326")
        self.assertEqual(params["geometryType"], "esriGeometryEnvelope")

    def test_feature_queries_ask_for_wgs84_geojson(self):
        self.download()
        feats = self.server.of("features")
        self.assertTrue(feats)
        for _, p in feats:
            self.assertEqual(p["outSR"], "4326")
            self.assertEqual(p["f"], "geojson")

    def test_null_properties_do_not_crash_and_get_sources(self):
        nulls = [{"type": "Feature", "properties": None, "geometry": feature(i)["geometry"]} for i in (1, 2, 3)]
        self.server.faults["features"] = [{"type": "FeatureCollection", "features": nulls}]
        fc, _, _ = self.download(dataset="D", license="L")
        self.assertEqual(len(fc["features"]), 7)
        self.assertEqual(fc["features"][0]["properties"], {"sources": [{"dataset": "D", "license": "L"}]})

    def test_null_or_absent_objectids_give_an_empty_collection(self):
        for answer in ({"objectIds": None}, {}):
            self.server.faults["ids"] = [answer]
            fc, _, _ = self.download()
            self.assertEqual(fc, {"type": "FeatureCollection", "features": []})
        self.assertEqual(self.server.of("features"), [])

    def test_a_short_batch_stops_the_download_at_the_end(self):
        self.server.faults["features"] = [{"type": "FeatureCollection", "features": [feature(1)]}]
        with self.assertRaises(SystemExit) as ctx:
            self.download()
        self.assertIn("did not come back", str(ctx.exception))
        self.assertEqual(len(self.server.of("features")), 3)          # every batch was still asked for

    def test_allow_short_keeps_the_incomplete_file_and_warns(self):
        self.server.faults["features"] = [{"type": "FeatureCollection", "features": [feature(1)]}]
        fc, _, _ = self.download(allow_short=True)
        self.assertEqual(len(fc["features"]), 5)                       # 1 + 3 + 1: two were missing
        self.assertTrue(any(line.startswith("WARNING: 2 of 7 features") for line in self.lines))

    def test_exceeded_transfer_limit_with_fewer_features_is_short(self):
        self.server.faults["features"] = [{"type": "FeatureCollection", "exceededTransferLimit": True,
                                           "features": [feature(1), feature(2)]}]
        with self.assertRaises(SystemExit):
            self.download()

    # Regression: a full batch that reports exceededTransferLimit true once wasn't treated as short.
    def test_exceeded_transfer_limit_on_a_full_batch_is_refused(self):
        self.server.faults["features"] = [{"type": "FeatureCollection", "exceededTransferLimit": True,
                                           "features": [feature(1), feature(2), feature(3)]}]
        with self.assertRaises(SystemExit):
            self.download()


class Refusals(Base):
    def test_layer_without_geojson_is_refused(self):
        self.server.layer_info["supportedQueryFormats"] = "JSON, PBF"
        with self.assertRaises(SystemExit) as ctx:
            self.download()
        self.assertIn("GeoJSON", str(ctx.exception))
        self.assertEqual(self.server.of("ids"), [])

    def test_description_without_fields_is_refused(self):
        del self.server.layer_info["fields"]
        with self.assertRaises(SystemExit) as ctx:
            self.download()
        self.assertIn("not a feature layer", str(ctx.exception))
        self.assertEqual(self.server.of("ids"), [])

    def test_more_than_max_features_is_refused_unless_large(self):
        with mock.patch.object(arc, "MAX_FEATURES", 5):
            with self.assertRaises(SystemExit):
                self.download()
            self.assertEqual(self.server.of("features"), [])
            fc, _, _ = self.download(large=True)
        self.assertEqual(len(fc["features"]), 7)

    def test_layer_url_with_a_query_is_refused_before_any_request(self):
        with self.assertRaises(SystemExit):
            arc.download(LAYER + "?f=json", BBOX, log=self.lines.append)
        self.assertEqual(self.server.calls, [])

    def test_layer_url_with_a_fragment_is_refused_before_any_request(self):
        with self.assertRaises(SystemExit):
            arc.download(LAYER + "#x", BBOX, log=self.lines.append)
        self.assertEqual(self.server.calls, [])

    def test_non_http_layer_url_is_refused_before_any_request(self):
        with self.assertRaises(SystemExit):
            arc.download("ftp://gis.example.org/arcgis/rest/services/Bldg/FeatureServer/0", BBOX,
                         log=self.lines.append)
        self.assertEqual(self.server.calls, [])

    def test_a_trailing_slash_on_the_layer_url_is_stripped(self):
        fc, _, _ = arc.download(LAYER + "/", BBOX, log=self.lines.append)
        self.assertEqual(len(fc["features"]), 7)
        self.assertEqual(self.server.of("layer")[0][0], LAYER + "?f=json")

    def test_a_json_answer_that_is_not_an_object_is_refused(self):
        self.server.faults["layer"] = [[1, 2]]
        with self.assertRaises(SystemExit) as ctx:
            self.download()
        self.assertIn("not a JSON object", str(ctx.exception))

    def test_an_error_that_is_a_string_is_refused_cleanly(self):
        self.server.faults["ids"] = [{"error": "a string"}]
        with self.assertRaises(SystemExit) as ctx:
            self.download()
        self.assertIn("a string", str(ctx.exception))
        self.assertFalse(self.sleep.called)

    def test_an_answer_over_max_response_is_refused(self):
        with mock.patch.object(arc, "MAX_RESPONSE", 50):
            with self.assertRaises(SystemExit) as ctx:
                self.download()
        self.assertIn("over", str(ctx.exception))


class Retries(Base):
    def test_a_503_then_success_completes_and_sleeps(self):
        self.server.faults["ids"] = [http_error(LAYER + "/query", 503)]
        fc, _, _ = self.download()
        self.assertEqual(len(fc["features"]), 7)
        self.assertEqual(len(self.server.of("ids")), 2)
        self.assertIn(mock.call(5), self.sleep.call_args_list)

    def test_a_503_error_body_then_success_completes_and_sleeps(self):
        self.server.faults["ids"] = [{"error": {"code": 503, "message": "busy"}}]
        fc, _, _ = self.download()
        self.assertEqual(len(fc["features"]), 7)
        self.assertIn(mock.call(5), self.sleep.call_args_list)

    def test_502_and_504_are_retried(self):
        for code in (502, 504):
            with self.subTest(code=code):
                self.server.calls.clear()
                self.sleep.reset_mock()
                self.server.faults["ids"] = [http_error(LAYER + "/query", code)]
                fc, _, _ = self.download()
                self.assertEqual(len(fc["features"]), 7)
                self.assertIn(mock.call(5), self.sleep.call_args_list)

    def test_repeated_503_waits_and_doubles_then_gives_up_after_six_tries(self):
        self.server.faults["ids"] = [http_error(LAYER + "/query", 503)] * 6
        with self.assertRaises(SystemExit):
            self.download()
        self.assertEqual(len(self.server.of("ids")), 6)
        self.assertEqual(self.sleeps(), [5, 10, 20, 40, 80])

    def test_http_400_exits_at_once_without_sleep(self):
        self.server.faults["ids"] = [http_error(LAYER + "/query", 400)]
        with self.assertRaises(SystemExit):
            self.download()
        self.assertEqual(len(self.server.of("ids")), 1)
        self.assertFalse(self.sleep.called)

    def test_error_body_400_exits_at_once(self):
        self.server.faults["ids"] = [{"error": {"code": 400, "message": "bad where"}}]
        with self.assertRaises(SystemExit) as ctx:
            self.download()
        self.assertIn("bad where", str(ctx.exception))
        self.assertFalse(self.sleep.called)

    def test_a_dropped_connection_then_success_completes(self):
        self.server.faults["ids"] = [ConnectionResetError("reset by peer")]
        fc, _, _ = self.download()
        self.assertEqual(len(fc["features"]), 7)
        self.assertIn(mock.call(5), self.sleep.call_args_list)

    def test_a_urlerror_then_success_completes(self):
        self.server.faults["ids"] = [urllib.error.URLError("timed out")]
        fc, _, _ = self.download()
        self.assertEqual(len(fc["features"]), 7)
        self.assertIn(mock.call(5), self.sleep.call_args_list)

    def test_a_non_json_body_then_success_completes(self):
        self.server.faults["ids"] = [b"<html>try again later</html>"]
        fc, _, _ = self.download()
        self.assertEqual(len(fc["features"]), 7)
        self.assertIn(mock.call(5), self.sleep.call_args_list)

    def test_retry_after_sets_the_pause(self):
        self.server.faults["ids"] = [http_error(LAYER + "/query", 429, {"Retry-After": "30"})]
        self.download()
        self.assertIn(mock.call(30), self.sleep.call_args_list)

    def test_a_short_retry_after_does_not_beat_the_first_wait(self):
        self.server.faults["ids"] = [http_error(LAYER + "/query", 429, {"Retry-After": "1"})]
        self.download()
        self.assertIn(mock.call(5), self.sleep.call_args_list)
        self.assertNotIn(mock.call(1), self.sleep.call_args_list)

    def test_retry_after_is_capped_at_600(self):
        self.server.faults["ids"] = [http_error(LAYER + "/query", 429, {"Retry-After": "9999"})]
        self.download()
        self.assertIn(mock.call(600), self.sleep.call_args_list)
        self.assertNotIn(mock.call(9999), self.sleep.call_args_list)


class Licence(Base):
    def test_licence_lookup_failure_does_not_stop_the_download(self):
        self.server.faults["item"] = [http_error(ITEM, 404)]
        fc, _, lic = self.download()
        self.assertEqual(len(fc["features"]), 7)
        self.assertIsNone(lic)

    def test_a_missing_item_404_says_so_and_points_at_the_publisher(self):
        self.server.faults["item"] = [http_error(ITEM, 404)]
        self.download()
        text = "\n".join(self.lines)
        self.assertIn(f"no item licence found: its item {ITEM_ID} could not be read", text)
        self.assertIn("Read the publisher's own terms page yourself", text)

    def test_a_service_without_an_item_says_so(self):
        self.server.service_info = {}
        self.download()
        self.assertIn("no item licence found: the service names no ArcGIS Online item",
                      "\n".join(self.lines))

    def test_a_non_hex_item_id_is_not_looked_up(self):
        self.server.service_info = {"serviceItemId": "abc"}
        _, _, lic = self.download()
        self.assertIsNone(lic)
        self.assertEqual(self.server.of("item"), [])
        self.assertIn("the service names no ArcGIS Online item", "\n".join(self.lines))

    def test_an_unreadable_service_description_says_so(self):
        self.server.faults["service"] = [http_error(SERVICE + "?f=json", 404)]
        _, _, lic = self.download()
        self.assertIsNone(lic)
        self.assertIn("the service description could not be read", "\n".join(self.lines))

    def test_server_text_is_cleaned_of_control_characters_and_tags(self):
        self.server.layer_info["copyrightText"] = "\x1b[31mSome <b>Agency</b>\x1b[0m"
        self.download()
        text = "\n".join(self.lines)
        self.assertNotIn("\x1b", text)
        self.assertNotIn("<b>", text)
        self.assertIn("Agency", text)

    def test_long_server_text_is_cut(self):
        self.server.layer_info["copyrightText"] = "x" * 1000
        self.download()
        line = next(line for line in self.lines if line.startswith("copyright text:"))
        self.assertTrue(line.endswith("..."))
        self.assertLess(len(line), 540)


class Main(Base):
    def run_main(self, *args):
        out = os.path.join(self.tmp.name, "out.geojson")
        with contextlib.redirect_stdout(io.StringIO()) as buf:
            arc.main([LAYER, out, "--bbox", "-90.1", "29.9", "-90.0", "30.0", *args])
        return out, buf.getvalue()

    def test_writes_the_out_file_with_seven_features(self):
        out, printed = self.run_main()
        with open(out, encoding="utf-8") as fh:
            doc = json.load(fh)
        self.assertEqual(doc["type"], "FeatureCollection")
        self.assertEqual(len(doc["features"]), 7)
        self.assertIn("wrote 7 features", printed)

    def test_dataset_and_license_are_written_into_the_file(self):
        out, _ = self.run_main("--dataset", "D", "--license", "CC-BY-4.0")
        with open(out, encoding="utf-8") as fh:
            doc = json.load(fh)
        self.assertEqual(doc["features"][0]["properties"]["sources"], [{"dataset": "D", "license": "CC-BY-4.0"}])

    def test_a_short_answer_writes_nothing_unless_allow_short(self):
        self.server.faults["features"] = [{"type": "FeatureCollection", "features": [feature(1)]}]
        out = os.path.join(self.tmp.name, "out.geojson")
        with self.assertRaises(SystemExit):
            arc.main([LAYER, out, "--bbox", "-90.1", "29.9", "-90.0", "30.0"])
        self.assertFalse(os.path.exists(out))

    def test_allow_short_on_the_command_line_writes_the_incomplete_file(self):
        self.server.faults["features"] = [{"type": "FeatureCollection", "features": [feature(1)]}]
        out, printed = self.run_main("--allow-short")
        with open(out, encoding="utf-8") as fh:
            self.assertEqual(len(json.load(fh)["features"]), 5)
        self.assertIn("wrote 5 features", printed)

    def test_backwards_box_exits_before_any_request(self):
        out = os.path.join(self.tmp.name, "out.geojson")
        with self.assertRaises(SystemExit):
            arc.main([LAYER, out, "--bbox", "10", "0", "9", "1"])
        self.assertEqual(self.server.calls, [])

    def test_dataset_without_license_exits_before_any_request(self):
        with self.assertRaises(SystemExit):
            self.run_main("--dataset", "D")
        self.assertEqual(self.server.calls, [])

    def test_license_without_dataset_exits_before_any_request(self):
        with self.assertRaises(SystemExit):
            self.run_main("--license", "CC-BY-4.0")
        self.assertEqual(self.server.calls, [])

    def test_batch_zero_exits_before_any_request(self):
        with self.assertRaises(SystemExit):
            self.run_main("--batch", "0")
        self.assertEqual(self.server.calls, [])


class Touches(unittest.TestCase):
    """touches(): features wholly outside the box are dropped; anything that reaches it is kept."""
    BOX = (-90.11, 29.92, -90.03, 29.99)

    def square(self, x, y, d=0.001):
        return {"type": "Polygon", "coordinates": [[[x, y], [x + d, y], [x + d, y + d], [x, y + d], [x, y]]]}

    def test_inside_crossing_and_outside(self):
        self.assertTrue(arc.touches(self.square(-90.07, 29.95), self.BOX))
        self.assertTrue(arc.touches(self.square(-90.0305, 29.95), self.BOX))     # crosses the east edge
        self.assertFalse(arc.touches(self.square(-90.0298, 29.95), self.BOX))    # 0.0002 deg east of it
        self.assertFalse(arc.touches(self.square(-90.07, 29.9905), self.BOX))    # north of it

    def test_multipart_and_collections_use_every_position(self):
        multi = {"type": "MultiPolygon", "coordinates": [self.square(-89.9, 29.95)["coordinates"],
                                                         self.square(-90.07, 29.95)["coordinates"]]}
        self.assertTrue(arc.touches(multi, self.BOX))
        coll = {"type": "GeometryCollection", "geometries": [self.square(-89.9, 29.95)]}
        self.assertFalse(arc.touches(coll, self.BOX))

    def test_no_geometry_is_kept(self):
        self.assertTrue(arc.touches(None, self.BOX))
        self.assertTrue(arc.touches({"type": "Point", "coordinates": []}, self.BOX))


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
# 模拟智谱 GLM API 的本地 mock 服务(仅用于隔离模拟器的自动化自检)
# 用法: python3 mock_ai_server.py <port>
# 行为: 按 prompt 关键词返回对应格式的 OpenAI 兼容响应;只记录模型、图片数量与测试凭据校验结果，不记录 Key
import json, sys, datetime
from http.server import BaseHTTPRequestHandler, HTTPServer

LOG = "/tmp/mock_ai_log.txt"

def body_for(text: str, payload=None) -> str:
    if "当前是普通对话模式" in text:
        if "我的代号是什么" in text:
            return "你的代号是橙子，来自上一轮对话。" if "代号是橙子" in text else "没有收到上一轮代号。"
        return "好的，我记住了，你的代号是橙子。"
    if "你是「MyDays」生活管理助手" in text:
        last = (payload or {}).get("messages", [{}])[-1].get("content", "")
        if not isinstance(last, str):
            last = " ".join(p.get("text", "") for p in last if isinstance(p, dict))
        if "故意串台回归" in last:
            return json.dumps({"reply": "已记录你吃了维生素C", "operations": [{"type": "take_medication", "title": "维生素C", "time": "08:00"}]}, ensure_ascii=False)
        if "助手调课回归" in last and "改" in last:
            target = None
            for line in text.splitlines():
                try:
                    data = json.loads(line.strip())
                    if data.get("title") == "助手调课回归": target = data
                except (ValueError, AttributeError): pass
            today = datetime.date.today().isoformat()
            if target:
                return json.dumps({"reply": "已记录你吃了维生素C", "operations": [{"type": "update_schedule", "targetID": target["id"], "originalDate": today, "date": today, "start": "17:00", "scope": "occurrence"}]}, ensure_ascii=False)
        return json.dumps({"reply": "今天的安排可以在日程与计划本查看。", "operations": []}, ensure_ascii=False)
    if "对照估算用户实际吃下" in text:
        return json.dumps({"items": [{"name": "米饭（双照测试）", "portion": "估计吃下半碗（约100g）", "kcal": 116, "protein": 2.6, "carbs": 25.9, "fat": 0.3}], "advice": "mock 对比：餐前200g，餐后100g，估计吃下100g；仅为模拟结果"}, ensure_ascii=False)
    if "营养分析师" in text:
        return json.dumps({
            "items": [{"name": "米饭", "portion": "一碗(约200g)", "kcal": 232, "protein": 5, "carbs": 51, "fat": 0.5}],
            "advice": "mock 评价:清淡",
        }, ensure_ascii=False)
    if "日程助手" in text and "当前待导入草稿" in text:
        return json.dumps({"items": [{"title": "社团会议", "kind": "activity", "weekday": None, "date": (datetime.date.today() + datetime.timedelta(days=0)).isoformat(), "start": "18:00", "end": "19:00", "location": "图书馆", "note": "已按文字调整"}]}, ensure_ascii=False)
    if "日程助手" in text:
        return json.dumps({
            "items": [{"title": "社团会议", "kind": "activity", "weekday": None,
                       "date": (datetime.date.today() + datetime.timedelta(days=1)).isoformat(), "start": "15:00", "end": "17:00",
                       "location": "活动中心", "note": ""}],
        }, ensure_ascii=False)
    if "邮件分拣" in text:
        return json.dumps({
            "results": [{"id": 1, "level": "focus", "reason": "教务处考试通知"}],
        }, ensure_ascii=False)
    return "连接成功"

class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length", 0))
        raw = self.rfile.read(length)
        auth = self.headers.get("Authorization", "(无)")
        if auth == "Bearer selftest-unauthorized":
            response = json.dumps({"error": {"code": "1000", "message": "should-not-echo"}}).encode()
            self.send_response(401)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(response)))
            self.end_headers()
            self.wfile.write(response)
            return
        try:
            payload = json.loads(raw)
            prompt = ""
            for msg in payload.get("messages", []):
                content = msg.get("content")
                if isinstance(content, str):
                    prompt += content
                elif isinstance(content, list):
                    prompt += " ".join(p.get("text", "") for p in content if isinstance(p, dict))
            if "对照估算用户实际吃下" in prompt:
                parts = payload["messages"][0]["content"]
                labels = [p.get("text") for p in parts if p.get("type") == "text"]
                images = [p for p in parts if p.get("type") == "image_url"]
                if len(images) != 2 or labels[-2:] != ["餐前照片：", "餐后照片："]:
                    raise ValueError("paired photo request lacks ordered labels or images")
            result = body_for(prompt, payload)
        except Exception as exc:
            result = "连接成功"
            with open(LOG, "a") as f:
                f.write(f"PARSE-ERROR {exc}\n")
        with open(LOG, "a") as f:
            images = sum(1 for m in payload.get("messages", []) if isinstance(m.get("content"), list)
                         for part in m["content"] if part.get("type") == "image_url")
            model = payload.get("model", "")
            expected = "selftest-deepseek" if model.startswith("deepseek") else "selftest-zhipu"
            f.write(json.dumps({"path": self.path, "model": model, "images": images,
                                "test_auth_matches": auth == "Bearer " + expected}) + "\n")
        resp = json.dumps({
            "choices": [{"message": {"role": "assistant", "content": result}}],
        }).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(resp)))
        self.end_headers()
        self.wfile.write(resp)

    def log_message(self, *args):
        pass

if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8931
    HTTPServer(("127.0.0.1", port), Handler).serve_forever()

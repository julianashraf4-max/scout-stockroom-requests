import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { usePrefs } from "@/lib/prefs";
import { actionsFor, type ReqAction } from "@/lib/reservations";
import { bookingOverdue } from "@/lib/booking";
import { reservationsQuery, equipmentQuery } from "@/lib/store-queries";
import { Button } from "@/components/ui/button";
import { Badge } from "@/components/ui/badge";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Dialog, DialogContent, DialogHeader, DialogTitle } from "@/components/ui/dialog";
import type { Key } from "@/lib/i18n";

const statuses = ["pending", "approved", "rejected", "picked_up", "returned", "cancelled"] as const;
export function errText(msg: string, t: (k: Key) => string) {
  if (msg.includes("NOT_ENOUGH_STOCK")) return t("bookingConflict");
  if (msg.includes("PICKUP_NOT_DUE")) return t("pickupNotDue");
  if (msg.includes("STORE_FRIDAY")) return t("fridayClosed");
  if (msg.includes("NOTE_REQUIRED")) return t("noteRequired");
  return msg;
}

export function RequestsTab({ staff, meId }: { staff: boolean; meId: string }) {
  const { t, lang } = usePrefs();
  const qc = useQueryClient();
  const reqs = useQuery({ ...reservationsQuery, refetchInterval: 15000 });
  const [filter, setFilter] = useState<string>("all");
  const [act, setAct] = useState<{ id: string; action: ReqAction | "note" } | null>(null);
  const [note, setNote] = useState("");
  const [ext, setExt] = useState(false);
  const fmt = (d: string | null) => d ? new Date(d).toLocaleString(lang === "ar" ? "ar-EG" : "en-GB", { dateStyle: "medium", timeStyle: "short" }) : "—";
  const refresh = () => ["requests", "items", "booking-schedule", "events"].forEach((k) => qc.invalidateQueries({ queryKey: [k] }));
  async function run(id: string, action: ReqAction | "note", n?: string) {
    const { error } = action === "approve" || action === "reject"
      ? await supabase.rpc("decide_request", { _request_id: id, _approve: action === "approve" })
      : await supabase.rpc("advance_request", { _request_id: id, _action: action, ...(n ? { _note: n } : {}) });
    if (error) { toast.error(errText(error.message, t)); return; }
    if ((action === "approve" || action === "reject") && n) await supabase.rpc("advance_request", { _request_id: id, _action: "note", _note: n });
    toast.success(t("saved")); setAct(null); setNote(""); refresh();
  }
  if (reqs.isError) return <div className="py-10 text-center"><p>{t("loadError")}</p><Button onClick={() => reqs.refetch()}>{t("retry")}</Button></div>;
  const list = (reqs.data ?? []).filter((r) => filter === "all" || (filter === "overdue" ? bookingOverdue(r.status, r.due_at) : r.status === filter));
  return (
    <div className="mt-4 space-y-3">
      <div className="flex flex-wrap gap-2">
        {["all", ...statuses, "overdue"].map((s) => <Button key={s} size="sm" variant={filter === s ? "default" : "outline"} onClick={() => setFilter(s)}>{t(s as Key)}</Button>)}
        <div className="flex-1" />
        {staff && <Button size="sm" onClick={() => setExt(true)}>{t("externalIssue")}</Button>}
      </div>
      {!list.length && <p className="py-10 text-center text-muted-foreground">{t("noRequests")}</p>}
      {list.map((r) => {
        const late = bookingOverdue(r.status, r.due_at);
        return (
          <div key={r.id} className={`flex flex-wrap items-center gap-3 rounded-xl border bg-card p-4 ${late ? "border-destructive" : ""}`}>
            <div className="min-w-0 flex-1 space-y-1">
              <p className="font-bold">{r.items?.name} × {r.quantity} {r.items?.unit}</p>
              <p className="text-xs text-muted-foreground">{staff && `${r.who} · `}{t("pickupDate")}: {fmt(r.pickup_at)} · {t("returnDate")}: {fmt(r.due_at)}</p>
              {(r.note || r.pickup_note || r.return_note) && <p className="text-xs">{[r.note, r.pickup_note, r.return_note].filter(Boolean).join(" · ")}</p>}
              {r.source === "external" && <Badge variant="outline">{t("external")}</Badge>}
            </div>
            <Badge variant={late || r.status === "rejected" ? "destructive" : r.status === "pending" ? "outline" : "default"}>{late ? t("overdue") : t(r.status as Key)}</Badge>
            <div className="flex flex-wrap gap-1">
              {actionsFor(r.status, staff, r.user_id === meId).map((a) => <Button key={a} size="sm" variant={a === "reject" || a === "cancel" ? "outline" : "default"} onClick={() => setAct({ id: r.id, action: a })}>{t(a)}</Button>)}
              {staff && <Button size="sm" variant="ghost" onClick={() => setAct({ id: r.id, action: "note" })}>{t("addNote")}</Button>}
            </div>
          </div>
        );
      })}
      <Dialog open={!!act} onOpenChange={(o) => !o && setAct(null)}>
        <DialogContent dir={lang === "ar" ? "rtl" : "ltr"}>
          <DialogHeader><DialogTitle>{act && t(act.action === "note" ? "addNote" : act.action)}</DialogTitle></DialogHeader>
          {act && <form className="space-y-3" onSubmit={(e) => { e.preventDefault(); run(act.id, act.action, note); }}>
            <div className="space-y-1"><Label htmlFor="action-note">{t("notes")}</Label><Input id="action-note" required={act.action === "note"} value={note} onChange={(e) => setNote(e.target.value)} /></div>
            <Button type="submit" className="w-full">{t("save")}</Button>
          </form>}
        </DialogContent>
      </Dialog>
      {ext && <ExternalDialog onClose={() => { setExt(false); refresh(); }} />}
    </div>
  );
}

function ExternalDialog({ onClose }: { onClose: () => void }) {
  const { t, lang } = usePrefs();
  const items = useQuery(equipmentQuery);
  const [f, setF] = useState({ item: "", qty: 1, who: "", due: "", note: "" });
  async function save(e: React.FormEvent) {
    e.preventDefault();
    const { error } = await supabase.rpc("issue_external", { _item: f.item, _quantity: f.qty, _borrower: f.who, _due: new Date(f.due).toISOString(), _note: f.note });
    if (error) { toast.error(errText(error.message, t)); return; }
    toast.success(t("saved")); onClose();
  }
  return (
    <Dialog open onOpenChange={(o) => !o && onClose()}>
      <DialogContent dir={lang === "ar" ? "rtl" : "ltr"}>
        <DialogHeader><DialogTitle>{t("externalIssue")}</DialogTitle></DialogHeader>
        <form onSubmit={save} className="space-y-3">
          <select aria-label={t("tabStore")} required className="h-9 w-full rounded-md border bg-background px-3" value={f.item} onChange={(e) => setF({ ...f, item: e.target.value })}>
            <option value="">—</option>{(items.data ?? []).map((i) => <option key={i.id} value={i.id}>{i.name} ({i.quantity})</option>)}
          </select>
          <div className="space-y-1"><Label htmlFor="ext-qty">{t("quantity")}</Label><Input id="ext-qty" type="number" min={1} value={f.qty} onChange={(e) => setF({ ...f, qty: Number(e.target.value) })} /></div>
          <div className="space-y-1"><Label htmlFor="ext-who">{t("borrower")}</Label><Input id="ext-who" required value={f.who} onChange={(e) => setF({ ...f, who: e.target.value })} /></div>
          <div className="space-y-1"><Label htmlFor="ext-due">{t("returnDate")}</Label><Input id="ext-due" type="datetime-local" required value={f.due} onChange={(e) => setF({ ...f, due: e.target.value })} /></div>
          <div className="space-y-1"><Label htmlFor="ext-note">{t("notes")}</Label><Input id="ext-note" required value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} /></div>
          <Button type="submit" className="w-full">{t("save")}</Button>
        </form>
      </DialogContent>
    </Dialog>
  );
}

import { createFileRoute } from "@tanstack/react-router";
import { useEffect, useState } from "react";
import { ShieldCheck, Stethoscope, Users } from "lucide-react";

import { ClinicLayout } from "@/components/clinic-layout";
import { supabase } from "@/integrations/supabase/client";
import { Card } from "@/components/ui/card";

export const Route = createFileRoute("/_authenticated/medicos")({
  component: MedicosPage,
});

interface Medico {
  user_id: string;
  email: string;
  criado_em: string;
  ultimo_acesso: string | null;
  pacientes: number;
  pacientes_na_lixeira: number;
  avaliacoes: number;
  avaliacoes_respondidas: number;
  ultima_atividade: string | null;
  eh_admin: boolean;
}

function MedicosPage() {
  const [medicos, setMedicos] = useState<Medico[]>([]);
  const [erro, setErro] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    (async () => {
      const { data, error } = await supabase.rpc("admin_medicos");
      if (error) {
        // O banco recusa quem não é admin. Em vez de uma tela vazia sem
        // explicação, dizemos o que aconteceu.
        setErro(
          error.message.includes("acesso restrito")
            ? "Esta página é só para administradores."
            : "Não foi possível carregar a lista de médicos.",
        );
      } else {
        setMedicos((data as Medico[]) ?? []);
      }
      setLoading(false);
    })();
  }, []);

  const totalPacientes = medicos.reduce((n, m) => n + Number(m.pacientes), 0);
  const totalAvaliacoes = medicos.reduce((n, m) => n + Number(m.avaliacoes), 0);

  return (
    <ClinicLayout>
      <div className="mb-6">
        <h1 className="flex items-center gap-2 text-2xl font-bold text-secondary">
          <Stethoscope className="h-6 w-6 text-primary" />
          Médicos cadastrados
        </h1>
        <p className="mt-1 text-sm text-muted-foreground">
          Quem tem conta no Avante Questionários e o quanto cada um usa. Os pacientes de cada médico
          continuam visíveis só para ele — aqui aparecem apenas os números.
        </p>
      </div>

      {loading ? (
        <Card className="p-6 text-sm text-muted-foreground">Carregando…</Card>
      ) : erro ? (
        <Card className="p-6 text-sm text-destructive">{erro}</Card>
      ) : (
        <>
          <section className="mb-6 grid gap-4 sm:grid-cols-3">
            <Card className="p-5">
              <div className="text-xs uppercase tracking-wide text-muted-foreground">Médicos</div>
              <div className="mt-1 text-3xl font-semibold text-secondary">{medicos.length}</div>
            </Card>
            <Card className="p-5">
              <div className="text-xs uppercase tracking-wide text-muted-foreground">
                Pacientes na plataforma
              </div>
              <div className="mt-1 text-3xl font-semibold text-secondary">{totalPacientes}</div>
            </Card>
            <Card className="p-5">
              <div className="text-xs uppercase tracking-wide text-muted-foreground">
                Avaliações
              </div>
              <div className="mt-1 text-3xl font-semibold text-secondary">{totalAvaliacoes}</div>
            </Card>
          </section>

          <Card className="divide-y">
            {medicos.length === 0 ? (
              <div className="p-6 text-sm text-muted-foreground">Nenhum médico cadastrado.</div>
            ) : (
              medicos.map((m) => (
                <div
                  key={m.user_id}
                  className="flex flex-wrap items-center justify-between gap-4 p-4"
                >
                  <div className="min-w-0">
                    <div className="flex items-center gap-2">
                      <span className="font-medium text-secondary">{m.email}</span>
                      {m.eh_admin && (
                        <span className="inline-flex items-center gap-1 rounded-full bg-primary/15 px-2 py-0.5 text-[11px] font-medium text-primary">
                          <ShieldCheck className="h-3 w-3" />
                          admin
                        </span>
                      )}
                    </div>
                    <div className="mt-0.5 text-xs text-muted-foreground">
                      cadastrado em {formatarData(m.criado_em)} · último acesso{" "}
                      {formatarQuando(m.ultimo_acesso)}
                      {Number(m.pacientes_na_lixeira) > 0 && (
                        <> · {m.pacientes_na_lixeira} na lixeira</>
                      )}
                    </div>
                  </div>

                  <div className="flex items-center gap-6 text-sm">
                    <div className="text-right">
                      <div className="flex items-center justify-end gap-1 text-xs text-muted-foreground">
                        <Users className="h-3 w-3" />
                        pacientes
                      </div>
                      <div className="font-semibold text-secondary">{m.pacientes}</div>
                    </div>
                    <div className="text-right">
                      <div className="text-xs text-muted-foreground">respondidas</div>
                      <div className="font-semibold text-secondary">
                        {m.avaliacoes_respondidas}
                        <span className="text-xs font-normal text-muted-foreground">
                          /{m.avaliacoes}
                        </span>
                      </div>
                    </div>
                    <div className="hidden text-right sm:block">
                      <div className="text-xs text-muted-foreground">última resposta</div>
                      <div className="text-xs text-secondary">
                        {formatarQuando(m.ultima_atividade)}
                      </div>
                    </div>
                  </div>
                </div>
              ))
            )}
          </Card>
        </>
      )}
    </ClinicLayout>
  );
}

function formatarData(iso: string) {
  return new Date(iso).toLocaleDateString("pt-BR");
}

/** "nunca" diz mais que uma data vazia — o que importa é se a pessoa voltou. */
function formatarQuando(iso: string | null) {
  if (!iso) return "nunca";
  const dias = Math.floor((Date.now() - new Date(iso).getTime()) / 86_400_000);
  if (dias === 0) return "hoje";
  if (dias === 1) return "ontem";
  if (dias < 30) return `há ${dias} dias`;
  return new Date(iso).toLocaleDateString("pt-BR");
}

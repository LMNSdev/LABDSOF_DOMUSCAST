# Ensaio de transcrição com voz humana

O [manifesto](portimao-2027-01-02.json) identifica a sessão pública, o excerto de 12 minutos, o modelo, a duração de processamento e os hashes. A [verificação de marcos](marcos-portimao-2027-01-02.json) usa factos resumidos na [ata publicada pela entidade](https://www.jf-portimao.pt/pub/acta03-2026.pdf). Confere 16 nomes, números e datas selecionados após a transcrição: 15 aparecem literalmente e um nome tem uma letra adicional. A ata publicada não é um texto palavra por palavra; este resultado não é WER.

O áudio e a transcrição integral estão na pasta local ignorada pelo Git `../resultados/ensaio-portimao-2027-01-02/`. Para repetir a verificação nesse ambiente:

```bash
python3 docs/sprintC/avaliacao-ia/ensaios_externos/validar_marcos.py \
  --saida /caminho/privado/marcos.json
```

O script recusa áudio ou transcrição cujos hashes difiram do manifesto. A origem do áudio e da ata permanece identificada; este teste não é apresentado como uma assembleia de condomínio.

"""Rebuild the optional orbital art pack independently of the first five machines."""
import argparse
import json
from pathlib import Path
from build import ROOT, verify
import silo
import orbiter

PACK = ROOT / 'model-packs/foundry-orbital'


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--report',type=Path)
    args=parser.parse_args()
    data={}
    for mod in (silo,orbiter):
        model=mod.build()
        stats=verify(model)
        stats['checks']=mod.validate()
        stats['runtime_parts']=[part.name for part in model.parts if part.name.startswith('anim_')]
        model.save(PACK/(model.name+'.glb'))
        print(model.name,stats['triangles'],stats['surfaces'],stats['runtime_parts'])
        data[model.name]=stats
    if args.report:
        args.report.parent.mkdir(parents=True,exist_ok=True)
        args.report.write_text(json.dumps(data,indent=2)+'\n',encoding='utf8')


if __name__=='__main__':
    main()

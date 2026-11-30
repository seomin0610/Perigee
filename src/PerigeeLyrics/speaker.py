import glob, os, sys, numpy as np, torch
import coremltools as ct
from coremltools.models.neural_network import quantization_utils
from pyannote.audio import Model

root = sys.argv[1] if len(sys.argv) > 1 else glob.glob(os.path.expanduser("~/.cache/huggingface/hub/models--pyannote--speaker-diarization-community-1/snapshots/*"))[0]
r = Model.from_pretrained(f"{root}/embedding").eval().resnet


class Net(torch.nn.Module):
    def __init__(self):
        super().__init__()
        self.r = r

    def forward(self, fbank):
        r = self.r
        h = torch.relu(r.bn1(r.conv1(fbank.permute(0, 2, 1).unsqueeze(1))))
        h = r.layer4(r.layer3(r.layer2(r.layer1(h)))).flatten(1, 2)
        mean = h.mean(-1)
        var = ((h - mean.unsqueeze(-1)) ** 2).sum(-1) / (h.shape[-1] - 1)
        return r.seg_1(torch.cat([mean, torch.sqrt(var + 1e-10)], -1))


fb = torch.randn(3, 198, 80)
with torch.no_grad():
    assert (Net()(fb) - r(fb)[1]).abs().max() < 1e-3
ml = ct.convert(torch.jit.trace(Net().eval(), fb[:1]), inputs=[ct.TensorType(name="fbank", shape=(1, 198, 80))], outputs=[ct.TensorType(name="embedding")],
                convert_to="neuralnetwork", minimum_deployment_target=ct.target.iOS14)
ml = quantization_utils.quantize_weights(ml, nbits=16)
ml.short_description = "WeSpeaker ResNet34 speaker embedding (pyannote speaker-diarization-community-1), CC-BY-4.0"
ml.save("RLSpeaker.mlmodel")

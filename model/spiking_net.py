#!/usr/bin/env python
# coding: utf-8

# The original school project's notebook: the first 3-channel network, 50 time steps.
# The network the hardware runs now (16 channels, 2x2 pooling, 2 time steps) is
# trained and exported by model/export_rtl.py.

# In[147]:


# imports
import snntorch as snn
from snntorch import spikegen
from snntorch import surrogate
from snntorch import backprop
from snntorch import functional as SF
from snntorch import utils
from snntorch import spikeplot as splt

import torch
import torch.nn as nn
from torch.utils.data import DataLoader
from torchvision import datasets, transforms
import torch.nn.functional as F

import matplotlib.pyplot as plt
import numpy as np
import itertools


# In[148]:


# dataloader arguments
batch_size = 128
data_path='/tmp/data/mnist'

dtype = torch.float
device = torch.device("cuda") if torch.cuda.is_available() else torch.device("mps") if torch.backends.mps.is_available() else torch.device("cpu")


# In[149]:


print(device)


# In[150]:


# Define a transform
transform = transforms.Compose([
            transforms.Resize((28, 28)),
            transforms.Grayscale(),
            transforms.ToTensor(),
            transforms.Normalize((0,), (1,))])

mnist_train = datasets.MNIST(data_path, train=True, download=True, transform=transform)
mnist_test = datasets.MNIST(data_path, train=False, download=True, transform=transform)

# Create DataLoaders
train_loader = DataLoader(mnist_train, batch_size=batch_size, shuffle=True, drop_last=True)
test_loader = DataLoader(mnist_test, batch_size=batch_size, shuffle=True, drop_last=True)


# In[151]:


# neuron and simulation parameters
spike_grad = surrogate.fast_sigmoid(slope=25)
beta = 0.5
num_steps = 50


# In[ ]:


#  Initialize Network
net = nn.Sequential(nn.Conv2d(1, 3, 5),
                    snn.Leaky(beta=beta, spike_grad=spike_grad, init_hidden=True),
                    nn.Flatten(),
                    nn.Linear(3*24*24, 10),
                    snn.Leaky(beta=beta, spike_grad=spike_grad, init_hidden=True, output=True)
                    ).to(device)


# In[381]:


def forward_pass(net, num_steps, data):
  mem_rec = []
  spk_rec = []
  utils.reset(net)  # resets hidden states for all LIF neurons in net

  for step in range(num_steps):
      spk_out, mem_out = net(data)
      spk_rec.append(spk_out)
      mem_rec.append(mem_out)

  return torch.stack(spk_rec), torch.stack(mem_rec)


# In[382]:


data, targets = next(iter(train_loader))
data = data.to(device)
targets = targets.to(device)


# In[383]:


spk_rec, mem_rec = forward_pass(net, num_steps, data)


# In[384]:


# already imported snntorch.functional as SF
loss_fn = SF.ce_rate_loss()



def batch_accuracy(train_loader, net, num_steps):
  with torch.no_grad():
    total = 0
    acc = 0
    net.eval()

    train_loader = iter(train_loader)
    for data, targets in train_loader:
      data = data.to(device)
      targets = targets.to(device)
      spk_rec, _ = forward_pass(net, num_steps, data)

      acc += SF.accuracy_rate(spk_rec, targets) * spk_rec.size(1)
      total += spk_rec.size(1)

  return acc/total


# In[386]:


optimizer = torch.optim.Adam(net.parameters(), lr=1e-2, betas=(0.9, 0.999))
num_epochs = 1
loss_hist = []
test_acc_hist = []
counter = 0

# Outer training loop
for epoch in range(num_epochs):

    # Training loop
    for data, targets in iter(train_loader):
        data = data.to(device)
        targets = targets.to(device)

        # forward pass
        net.train()
        spk_rec, _ = forward_pass(net, num_steps, data)

        # initialize the loss & sum over time
        loss_val = loss_fn(spk_rec, targets)

        # Gradient calculation + weight update
        optimizer.zero_grad()
        loss_val.backward()
        optimizer.step()

        # Store loss history for future plotting
        loss_hist.append(loss_val.item())

        # Test set
        if counter % 50 == 0:
            with torch.no_grad():
                net.eval()

            # Test set forward pass
            test_acc = batch_accuracy(test_loader, net, num_steps)
            print(f"Iteration {counter}, Test Acc: {test_acc * 100:.2f}%\n")
            test_acc_hist.append(test_acc.item())

        counter += 1


# In[454]:


# Convert the DataLoader into an iterator
data_iterator = iter(test_loader)
samp=12

# Get the first batch from the iterator
# The batch will contain (images, labels)
images, labels = next(data_iterator)

# The 'images' tensor will have a shape like [batch_size, 1, 28, 28]
# We need to select just the first image in the batch.
single_image = images[samp].to(device)

# 'single_image' now has a shape of [1, 28, 28] (Channels, Height, Width)
# You can also get the corresponding label:
single_label = labels[samp]
input_tensor=single_image.unsqueeze(0)
print(f"Shape of the single image: {single_image.shape}")
print(f"Label of the single image: {single_label.item()}")

print(input_tensor.shape)


# In[ ]:


# testing the prediciton inferencing  
spk_rec, _ = forward_pass(net, num_steps, input_tensor)
spikes=spk_rec.cpu().detach().numpy()
counter=[0,0,0,0,0,0,0,0,0,0]
for i in range(len(spikes)):
    for j in range(10):
        if spikes[i][0][j] == 1:
            counter[j] +=1

max_count=max(counter)
prediction=counter.index(max_count)
print(prediction, single_label)


# In[ ]:


acc = SF.accuracy_rate(spk_rec, targets) * spk_rec.size(1)


# Now the model parameters are extracted one by one and converted to signed hex:

# In[ ]:


import binascii
state_dict= net.state_dict()
tens1=state_dict['3.weight'] #change the key to get different layers
arr=tens1.cpu().numpy()
samp=arr[9] # index different neuron or filter weights
print(samp)

subset_scaled = samp*256
rounded= np.floor(subset_scaled + 0.5).astype(int)
rounded_hex=[]
for i in range(len(rounded)):
        inter=int(rounded[i])
        val=binascii.hexlify((inter).to_bytes(2, byteorder="big", signed=True))
        rounded_hex.append(val.decode())
        
        
print(rounded)
print(rounded_hex)



